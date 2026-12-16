import Foundation

/// 測速資料：先用手機裡的快取（沒有就用 App 內建的），再從 GitHub 抓最新的
final class CameraStore: ObservableObject {
    @Published private(set) var cameras: [Camera] = []
    @Published private(set) var changed = ""      // 官方資料最後變動
    @Published private(set) var checked = ""      // GitHub 最近檢查時間
    @Published private(set) var lastError: String?
    @Published private(set) var updating = false
    private(set) var lastFetch: Date?

    static let bases = ["https://yanshaoyang.github.io/speedcam-tw/data/",
                        "https://raw.githubusercontent.com/yanshaoyang/speedcam-tw/main/web/data/"]

    private var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cameras.json")
    }

    init() {
        if let d = try? Data(contentsOf: cacheURL), apply(d) { return }
        if let u = Bundle.main.url(forResource: "cameras", withExtension: "json"), let d = try? Data(contentsOf: u) { _ = apply(d) }
    }

    @discardableResult
    private func apply(_ d: Data) -> Bool {
        guard let p = CameraData.parse(d), !p.cams.isEmpty else { return false }
        cameras = p.cams
        changed = p.changed
        return true
    }

    func refreshIfStale() {
        if let t = lastFetch, Date().timeIntervalSince(t) < 6 * 3600 { return }
        refresh()
    }

    func refresh() {
        guard !updating else { return }
        updating = true
        fetch(0)
    }

    private func fetch(_ i: Int) {
        guard i < Self.bases.count else {
            updating = false
            if lastError == nil { lastError = "抓不到最新資料，先用手機裡的資料" }
            return
        }
        var req = URLRequest(url: URL(string: Self.bases[i] + "cameras.json")!)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, resp, err in
            DispatchQueue.main.async {
                guard let data = data, (resp as? HTTPURLResponse)?.statusCode == 200, self.apply(data) else {
                    self.lastError = err?.localizedDescription
                    self.fetch(i + 1)
                    return
                }
                try? FileManager.default.createDirectory(at: self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: self.cacheURL, options: .atomic)
                self.lastFetch = Date()
                self.lastError = nil
                self.updating = false
                self.fetchStatus(Self.bases[i])
            }
        }.resume()
    }

    private func fetchStatus(_ base: String) {
        URLSession.shared.dataTask(with: URL(string: base + "status.json")!) { data, _, _ in
            guard let data = data, let s = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            DispatchQueue.main.async {
                self.checked = s["checked"] as? String ?? ""
                if (s["ok"] as? Bool) == false { self.lastError = "今天官方資料抓取失敗，先用 \(self.changed.prefix(10)) 的資料" }
            }
        }.resume()
    }
}
