import Foundation

// 測速照相判斷邏輯（與網頁版 web/core.js、app.js 相同規則）。只用 Foundation，可單獨編譯測試。

/// 一支測速照相機（cameras.json 的一列）
struct Camera: Hashable {
    let lat: Double
    let lon: Double
    let limit: Int          // 0 = 速限不明
    let heading: Double?    // 行車方向角度（北=0）；nil = 雙向或不明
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
            cams.append(Camera(lat: lat, lon: lon, limit: (r[2] as? NSNumber)?.intValue ?? 0,
                               heading: h < 0 ? nil : h, address: r[4] as? String ?? "",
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

enum AlertKind { case notice, over }

struct TrackerOptions {
    var dirFilter = true
    var margin = 0.0
    var softUnder = true    // 沒超速時也輕輕提醒
    var range = 1200.0
}

/// 決定什麼時候提醒：前方、同方向、橫向偏離不大的照相機；超速才大聲警告
final class Tracker {
    struct Display { let camera: Camera; let distance: Double; let over: Bool }
    struct Result { var alert: AlertKind?; var newCamera: Camera? }

    var muted: Set<String> = []
    private(set) var display: Display?

    private struct Active { let cam: Camera; var hits = 0; var stage = 0; var minD: Double; var miss = 0; var overAlerted = false; var d: Double }
    private var active: Active?
    private var passed: [String: Date] = [:]
    static let passedSeconds = 120.0

    static func alertDistance(_ kmh: Double) -> Double { min(1000, max(300, kmh * 8)) }
    static func isOver(_ kmh: Double, _ limit: Int, _ margin: Double) -> Bool { limit > 0 && kmh > Double(limit) + margin }

    struct Eval { let d: Double; let along: Double; let cross: Double; let ahead: Bool; let dirOk: Bool }

    static func evaluate(_ cam: Camera, _ pos: Position, heading: Double, dirFilter: Bool) -> Eval {
        let d = Geo.distance(pos.lat, pos.lon, cam.lat, cam.lon)
        let rel = Geo.angleDiff(Geo.bearing(pos.lat, pos.lon, cam.lat, cam.lon), heading)
        let along = d * cos(Geo.rad(rel))
        let cross = abs(d * sin(Geo.rad(rel)))
        let ahead = along > -5 && cross <= 70 + 0.15 * max(along, 0)
        let dirOk = !dirFilter || cam.heading == nil || Geo.angleDiff(cam.heading!, heading) <= 80
        return Eval(d: d, along: along, cross: cross, ahead: ahead, dirOk: dirOk)
    }

    func findNext(_ cams: [Camera], _ pos: Position, _ opts: TrackerOptions, now: Date) -> (cam: Camera, d: Double)? {
        guard let heading = pos.heading else { return nil }
        let dLat = opts.range / 111000, dLon = opts.range / (111000 * cos(Geo.rad(pos.lat)))
        var best: (cam: Camera, d: Double, along: Double)?
        for cam in cams {
            if abs(cam.lat - pos.lat) > dLat || abs(cam.lon - pos.lon) > dLon { continue }
            if skip(cam.id, now: now) { continue }
            let e = Tracker.evaluate(cam, pos, heading: heading, dirFilter: opts.dirFilter)
            if e.d > opts.range || !e.ahead || !e.dirOk { continue }
            if best == nil || e.along < best!.along { best = (cam, e.d, e.along) }
        }
        return best.map { (cam: $0.cam, d: $0.d) }
    }

    private func skip(_ id: String, now: Date) -> Bool {
        if muted.contains(id) { return true }
        if let t = passed[id], now.timeIntervalSince(t) < Tracker.passedSeconds { return true }
        return false
    }

    func reset() { active = nil; display = nil }

    func update(_ pos: Position, cams: [Camera], opts: TrackerOptions, now: Date = Date()) -> Result {
        var result = Result()
        let moving = pos.kmh >= 8 && pos.heading != nil && pos.accuracy <= 80
        let next = moving ? findNext(cams, pos, opts, now: now) : nil
        var over = false

        if let n = next, active?.cam.id != n.cam.id {
            if let a = active, a.stage > 0 { passed[a.cam.id] = now }
            active = Active(cam: n.cam, minD: n.d, d: n.d)
        }
        if var a = active, let n = next, a.cam.id == n.cam.id {
            a.hits += 1; a.miss = 0; a.d = n.d; a.minD = min(a.minD, n.d)
            over = Tracker.isOver(pos.kmh, a.cam.limit, opts.margin)
            if a.stage == 0 && a.hits >= 2 && n.d <= Tracker.alertDistance(pos.kmh) {
                a.stage = 1
                result.newCamera = a.cam
                if over { result.alert = .over; a.overAlerted = true }
                else if opts.softUnder { result.alert = .notice }
            } else if a.stage >= 1 && over && n.d > 40 && (!a.overAlerted || (a.stage == 1 && n.d <= 150)) {
                if n.d <= 150 { a.stage = 2 }
                a.overAlerted = true
                result.alert = .over
            }
            active = a
        } else if var a = active, moving {
            // 照相機已不在前方：通過了，或連續 3 次不符（轉彎離開）
            a.miss += 1
            if a.miss >= 3 || a.minD < 150 {
                if a.stage > 0 { passed[a.cam.id] = now }
                active = nil
            } else {
                active = a
            }
        }
        if let a = active, a.stage > 0 { display = Display(camera: a.cam, distance: a.d, over: over) } else { display = nil }
        return result
    }
}
