import Foundation

// 測速照相判斷邏輯。只用 Foundation，可單獨編譯測試（ios/Tests/main.swift）。

/// 一支測速照相機（cameras.json 的一列）
struct Camera: Hashable, Codable {
    let lat: Double
    let lon: Double
    let limit: Int          // 0 = 速限不明
    let heading: Double?    // 行車方向角度（北=0）；nil = 雙向或不明
    let axis: Double?       // 方向不明時的道路走向：0 = 南北、90 = 東西；nil = 不明
    let address: String
    let rawDirection: String

    var id: String { String(format: "%.5f,%.5f,%ld", lat, lon, heading.map { Int($0) } ?? -1) }
}

enum CameraData {
    struct Parsed { let cams: [Camera]; let changed: String; let source: String }

    static func parse(_ data: Data) -> Parsed? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = obj["cams"] as? [[Any]] else { return nil }
        var cams: [Camera] = []
        cams.reserveCapacity(rows.count)
        for r in rows where r.count >= 5 {
            guard let lat = (r[0] as? NSNumber)?.doubleValue, let lon = (r[1] as? NSNumber)?.doubleValue else { continue }
            let h = (r[3] as? NSNumber)?.doubleValue ?? -1
            let ax = r.count > 6 ? ((r[6] as? NSNumber)?.doubleValue ?? -1) : -1
            cams.append(Camera(lat: lat, lon: lon, limit: (r[2] as? NSNumber)?.intValue ?? 0,
                               heading: h < 0 ? nil : h, axis: ax < 0 ? nil : ax,
                               address: r[4] as? String ?? "",
                               rawDirection: r.count > 5 ? (r[5] as? String ?? "") : ""))
        }
        return Parsed(cams: cams, changed: obj["changed"] as? String ?? "", source: obj["source"] as? String ?? "")
    }
}

enum Geo {
    static let R = 6371000.0
    static func rad(_ d: Double) -> Double { d * .pi / 180 }

    static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = rad(lat2 - lat1), dLon = rad(lon2 - lon1)
        let a = pow(sin(dLat / 2), 2) + cos(rad(lat1)) * cos(rad(lat2)) * pow(sin(dLon / 2), 2)
        return 2 * R * asin(min(1, sqrt(a)))
    }

    static func bearing(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let y = sin(rad(lon2 - lon1)) * cos(rad(lat2))
        let x = cos(rad(lat1)) * sin(rad(lat2)) - sin(rad(lat1)) * cos(rad(lat2)) * cos(rad(lon2 - lon1))
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    static func angleDiff(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? 360 - d : d
    }

    /// 行車方向角度 → 「往北」「往東南」…
    static func directionName(_ heading: Double) -> String {
        let names = ["往北", "往東北", "往東", "往東南", "往南", "往西南", "往西", "往西北"]
        let h = (heading.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return names[Int((h + 22.5) / 45) % 8]
    }
}

struct Position {
    let lat: Double
    let lon: Double
    let heading: Double?
    let kmh: Double
    let accuracy: Double
}

/// 由 GPS 點推算時速與行進方向（iPhone 沒給時才自己算）
struct MotionEstimator {
    private var prev: (lat: Double, lon: Double, t: Double)?
    private var anchor: (lat: Double, lon: Double)?
    private(set) var heading: Double?

    /// speed：公尺/秒（<0 表示無效）；course：度（<0 表示無效）；t：秒
    mutating func feed(lat: Double, lon: Double, t: Double, speed: Double, course: Double) -> (kmh: Double, heading: Double?) {
        var kmh: Double? = speed >= 0 ? speed * 3.6 : nil
        if kmh == nil, let p = prev, t > p.t { kmh = Geo.distance(p.lat, p.lon, lat, lon) / (t - p.t) * 3.6 }
        prev = (lat, lon, t)
        let k = kmh ?? 0
        if let a = anchor {
            if Geo.distance(a.lat, a.lon, lat, lon) >= 15 {
                heading = Geo.bearing(a.lat, a.lon, lat, lon)
                anchor = (lat, lon)
            }
        } else {
            anchor = (lat, lon)
        }
        if course >= 0 && k > 5 { heading = course }
        return (k, heading)
    }
}

enum AlertKind: String { case notice, over, passed }

struct TrackerOptions {
    var dirFilter = true
    var margin = 0.0
    var softUnder = true    // 沒超速時也輕輕提醒
    var range = 1200.0
    var firstDistance: Double?    // 第一次提醒距離（公尺）；nil = 依車速自動（時速 × 8，300～1000）
    var secondDistance: Double?   // 第二次提醒距離；nil = 不提醒第二次

    /// 這次要提醒的距離（遠到近）
    func stageDistances(kmh: Double) -> [Double] {
        let first = firstDistance ?? Tracker.alertDistance(kmh)
        var out = [first]
        if let s = secondDistance, s <= first - 100 { out.append(s) }
        return out
    }
}

/// 決定什麼時候提醒。1.1 版起同時追蹤多支照相機：旁邊誤判的照相機不會把真正那支的確認次數歸零。
final class Tracker {
    struct Display { let camera: Camera; let distance: Double; let over: Bool }
    struct Eval { let d: Double; let along: Double; let cross: Double; let ahead: Bool; let dirOk: Bool; let dirDiff: Double? }
    struct Event { let kind: AlertKind; let camera: Camera; let eval: Eval; let distance: Double }  // distance：唸給使用者聽的距離
    struct Result {
        var alert: Event?
        var newCameras: [Camera] = []
        var passed: [(camera: Camera, minD: Double)] = []
    }

    var muted: Set<String> = []
    private(set) var display: Display?

    private struct Track {
        let cam: Camera
        var e: Eval
        var hits = 0
        var stage = 0
        var minD: Double
        var miss = 0
        var overAlerted = false
        var finalDone = false   // 150 公尺內還超速的最後警告
    }
    private var tracks: [String: Track] = [:]
    private var passed: [String: Date] = [:]
    static let passedSeconds = 120.0

    static func alertDistance(_ kmh: Double) -> Double { min(1000, max(300, kmh * 8)) }
    static func isOver(_ kmh: Double, _ limit: Int, _ margin: Double) -> Bool { limit > 0 && kmh > Double(limit) + margin }

    /// 方向是否相符：有行車方向的差 80 度內；「南北／東西雙向」只看道路走向，差 60 度內；完全不明的不過濾
    static func dirCheck(_ cam: Camera, heading: Double) -> (ok: Bool, diff: Double?) {
        if let h = cam.heading {
            let d = Geo.angleDiff(h, heading)
            return (d <= 80, d)
        }
        if let a = cam.axis {
            let d = min(Geo.angleDiff(a, heading), Geo.angleDiff(a + 180, heading))
            return (d <= 60, d)
        }
        return (true, nil)
    }

    static func evaluate(_ cam: Camera, _ pos: Position, heading: Double, dirFilter: Bool) -> Eval {
        let d = Geo.distance(pos.lat, pos.lon, cam.lat, cam.lon)
        let rel = Geo.angleDiff(Geo.bearing(pos.lat, pos.lon, cam.lat, cam.lon), heading)
        let along = d * cos(Geo.rad(rel))
        let cross = abs(d * sin(Geo.rad(rel)))
        let ahead = along > -5 && cross <= 70 + 0.15 * max(along, 0)
        let dc = dirCheck(cam, heading: heading)
        return Eval(d: d, along: along, cross: cross, ahead: ahead, dirOk: !dirFilter || dc.ok, dirDiff: dc.diff)
    }

    /// 前方、方向相符、範圍內的照相機（近到遠）
    func candidates(_ cams: [Camera], _ pos: Position, _ opts: TrackerOptions, now: Date) -> [(cam: Camera, e: Eval)] {
        guard let heading = pos.heading else { return [] }
        let dLat = opts.range / 111000, dLon = opts.range / (111000 * cos(Geo.rad(pos.lat)))
        var out: [(cam: Camera, e: Eval)] = []
        for cam in cams {
            if abs(cam.lat - pos.lat) > dLat || abs(cam.lon - pos.lon) > dLon { continue }
            if skip(cam.id, now: now) { continue }
            let e = Tracker.evaluate(cam, pos, heading: heading, dirFilter: opts.dirFilter)
            if e.d <= opts.range && e.ahead && e.dirOk { out.append((cam: cam, e: e)) }
        }
        return out.sorted { $0.e.along < $1.e.along }
    }

    /// 相容舊介面：前方最近的一支
    func findNext(_ cams: [Camera], _ pos: Position, _ opts: TrackerOptions, now: Date) -> (cam: Camera, d: Double)? {
        candidates(cams, pos, opts, now: now).first.map { (cam: $0.cam, d: $0.e.d) }
    }

    /// 身旁 radius 公尺內的照相機與判斷結果（記錄「經過卻沒提醒」用）
    func nearby(_ cams: [Camera], _ pos: Position, radius: Double, dirFilter: Bool) -> [(cam: Camera, e: Eval)] {
        guard let heading = pos.heading else { return [] }
        let dLat = radius / 111000, dLon = radius / (111000 * cos(Geo.rad(pos.lat)))
        var out: [(cam: Camera, e: Eval)] = []
        for cam in cams where abs(cam.lat - pos.lat) <= dLat && abs(cam.lon - pos.lon) <= dLon {
            let e = Tracker.evaluate(cam, pos, heading: heading, dirFilter: dirFilter)
            if e.d <= radius { out.append((cam: cam, e: e)) }
        }
        return out
    }

    /// 最近一支照相機的距離（不分方向；省電判斷用）。within 範圍內沒有就回傳 nil
    static func nearestDistance(_ cams: [Camera], lat: Double, lon: Double, within: Double) -> Double? {
        let dLat = within / 111000, dLon = within / (111000 * cos(Geo.rad(lat)))
        var best: Double?
        for cam in cams where abs(cam.lat - lat) <= dLat && abs(cam.lon - lon) <= dLon {
            let d = Geo.distance(lat, lon, cam.lat, cam.lon)
            if d <= within && (best == nil || d < best!) { best = d }
        }
        return best
    }

    func wasAlerted(_ id: String) -> Bool { (tracks[id]?.stage ?? 0) > 0 || passed[id] != nil }

    private func skip(_ id: String, now: Date) -> Bool {
        if muted.contains(id) { return true }
        if let t = passed[id], now.timeIntervalSince(t) < Tracker.passedSeconds { return true }
        return false
    }

    func reset() { tracks = [:]; display = nil }

    func update(_ pos: Position, cams: [Camera], opts: TrackerOptions, now: Date = Date()) -> Result {
        var result = Result()
        let moving = pos.kmh >= 8 && pos.heading != nil && pos.accuracy <= 80
        let cands = moving ? candidates(cams, pos, opts, now: now) : []

        var seen: [String] = []
        for c in cands {
            let id = c.cam.id
            seen.append(id)
            var t = tracks[id] ?? Track(cam: c.cam, e: c.e, minD: c.e.d)
            t.hits += 1
            t.miss = 0
            t.e = c.e
            t.minD = min(t.minD, c.e.d)
            tracks[id] = t
        }
        if moving {
            // 不在前方的：通過了，或連續 3 次不符（轉彎離開）
            for (id, track) in tracks where !seen.contains(id) {
                var t = track
                t.miss += 1
                if t.miss >= 3 || t.minD < 150 {
                    if t.stage > 0 {
                        passed[id] = now
                        result.passed.append((camera: t.cam, minD: t.minD))
                    }
                    tracks[id] = nil
                } else {
                    tracks[id] = t
                }
            }
        }

        var alerts: [Event] = []
        let stages = opts.stageDistances(kmh: pos.kmh)
        for id in seen {   // 近到遠
            guard var t = tracks[id] else { continue }
            let over = Tracker.isOver(pos.kmh, t.cam.limit, opts.margin)
            if t.hits >= 2 && t.stage < stages.count && t.e.d <= stages[t.stage] {
                // 多段提醒（例如 1 公里、500 公尺）：一開始就在較近的距離時，直接跳到那一段
                if t.stage == 0 { result.newCameras.append(t.cam) }
                while t.stage + 1 < stages.count && t.e.d <= stages[t.stage + 1] { t.stage += 1 }
                let nominal = stages[t.stage]
                t.stage += 1
                if over {
                    alerts.append(Event(kind: .over, camera: t.cam, eval: t.e, distance: nominal))
                    t.overAlerted = true
                } else if opts.softUnder {
                    alerts.append(Event(kind: .notice, camera: t.cam, eval: t.e, distance: nominal))
                }
            } else if t.stage >= 1 && over && t.e.d > 40 && (!t.overAlerted || (!t.finalDone && t.e.d <= 150)) {
                // 兩段之間才開始超速，或 150 公尺內還超速：補一次超速警告
                if t.e.d <= 150 { t.finalDone = true }
                t.overAlerted = true
                alerts.append(Event(kind: .over, camera: t.cam, eval: t.e, distance: t.e.d))
            }
            tracks[id] = t
        }
        result.alert = alerts.first(where: { $0.kind == .over }) ?? alerts.first

        // 畫面：前方最近、已提醒過的那支；停車時保留原本的畫面
        if let id = seen.first(where: { (tracks[$0]?.stage ?? 0) > 0 }), let t = tracks[id] {
            display = Display(camera: t.cam, distance: t.e.d, over: Tracker.isOver(pos.kmh, t.cam.limit, opts.margin))
        } else if moving || display.map({ tracks[$0.camera.id] == nil }) ?? true {
            display = nil
        }
        passed = passed.filter { now.timeIntervalSince($0.value) < 600 }
        return result
    }
}
