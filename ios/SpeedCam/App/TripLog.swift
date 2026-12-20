import Foundation

/// 行車紀錄：每趟一個 JSON Lines 檔，保留 30 天；可一鍵匯出給開發者分析。
/// 另外保留最近 2 分鐘的軌跡，語音回報時一併記下「剛剛經過的路線」。
final class TripLog {
    static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("logs", isDirectory: true)
    }

    private var handle: FileHandle?
    private var trail: [(t: Double, lat: Double, lon: Double, kmh: Double, heading: Double, acc: Double)] = []
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone(identifier: "Asia/Taipei")
        return f
    }()
    private let fileStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "Asia/Taipei")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    var isOpen: Bool { handle != nil }

    func begin(_ fields: [String: Any]) {
        end([:])
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        prune()
        handle = open(Self.dir.appendingPathComponent("trip-\(fileStamp.string(from: Date())).jsonl"))
        trail.removeAll()
        write("start", fields)
    }

    func end(_ fields: [String: Any]) {
        guard handle != nil else { return }
        write("stop", fields)
        try? handle?.close()
        handle = nil
    }

    /// 寫一筆事件。沒在開車時（例如停車後用 Siri 記錄）寫到當天的 notes 檔
    func write(_ type: String, _ fields: [String: Any]) {
        var o = fields
        o["type"] = type
        o["t"] = iso.string(from: Date())
        guard JSONSerialization.isValidJSONObject(o),
              var data = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]) else { return }
        data.append(0x0A)
        if let h = handle {
            h.write(data)
        } else {
            try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
            let day = String(fileStamp.string(from: Date()).prefix(8))
            if let h = open(Self.dir.appendingPathComponent("notes-\(day).jsonl")) {
                h.write(data)
                try? h.close()
            }
        }
    }

    func addTrail(t: Double, lat: Double, lon: Double, kmh: Double, heading: Double?, acc: Double) {
        trail.append((t: t, lat: lat, lon: lon, kmh: kmh, heading: heading ?? -1, acc: acc))
        while let first = trail.first, t - first.t > 120 { trail.removeFirst() }
    }

    /// 最近 2 分鐘軌跡：[秒差, 緯度, 經度, 時速, 方向, 誤差]，每 2 秒一點
    func trailSnapshot() -> [[Double]] {
        guard let last = trail.last else { return [] }
        var out: [[Double]] = []
        var nextT = -Double.infinity
        for p in trail where p.t >= nextT {
            out.append([rnd(p.t - last.t, 0), rnd(p.lat, 6), rnd(p.lon, 6), rnd(p.kmh, 0), rnd(p.heading, 0), rnd(p.acc, 0)])
            nextT = p.t + 2
        }
        return out
    }

    /// 把最近 days 天的紀錄合成一個檔案（給分享面板用）
    static func exportFile(days: Double = 14, extra: [String: Any] = [:]) -> URL? {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return nil }
        let cutoff = Date().addingTimeInterval(-days * 86400)
        let picked = files.filter { $0.pathExtension == "jsonl" }.filter {
            ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) > cutoff
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !picked.isEmpty || !extra.isEmpty else { return nil }
        var all = Data()
        var snap = extra
        snap["type"] = "snapshot"
        if JSONSerialization.isValidJSONObject(snap), let d = try? JSONSerialization.data(withJSONObject: snap, options: [.sortedKeys]) {
            all.append(d)
            all.append(0x0A)
        }
        for f in picked {
            all.append(contentsOf: Array("{\"type\":\"file\",\"name\":\"\(f.lastPathComponent)\"}\n".utf8))
            if let d = try? Data(contentsOf: f) { all.append(d) }
        }
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmm"
        let out = fm.temporaryDirectory.appendingPathComponent("測速紀錄-\(f.string(from: Date())).txt")
        try? all.write(to: out, options: .atomic)
        return out
    }

    static func summary() -> String {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let trips = files.filter { $0.lastPathComponent.hasPrefix("trip-") }.count
        return "保存中的行車紀錄：\(trips) 趟（保留 30 天）"
    }

    private func open(_ url: URL) -> FileHandle? {
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return nil }
        h.seekToEndOfFile()
        return h
    }

    private func prune() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        for f in files {
            let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if m < cutoff { try? fm.removeItem(at: f) }
        }
    }
}

/// 四捨五入到小數 n 位（紀錄用，避免檔案太大）
func rnd(_ v: Double, _ n: Int) -> Double {
    guard v.isFinite else { return -1 }
    let p = pow(10.0, Double(n))
    return (v * p).rounded() / p
}
