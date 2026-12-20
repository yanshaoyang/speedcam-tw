import CoreLocation
import Foundation
import UIKit

/// 全 App 共用的物件（Siri 指令也從這裡拿）
final class AppModel {
    static let shared = AppModel()
    let settings: AppSettings
    let store: CameraStore
    let log: TripLog
    let custom: CustomStore
    let driver: Driver
    private init() {
        let s = AppSettings(), st = CameraStore(), l = TripLog(), cu = CustomStore()
        settings = s
        store = st
        log = l
        custom = cu
        driver = Driver(store: st, settings: s, log: l, custom: cu)
    }
}

/// 設定（存在手機裡）
final class AppSettings: ObservableObject {
    private let d = UserDefaults.standard
    @Published var voice: Bool { didSet { d.set(voice, forKey: "voice") } }
    @Published var softUnder: Bool { didSet { d.set(softUnder, forKey: "softUnder") } }
    @Published var duckOnOver: Bool { didSet { d.set(duckOnOver, forKey: "duckOnOver") } }
    @Published var margin: Int { didSet { d.set(margin, forKey: "margin") } }
    @Published var dirFilter: Bool { didSet { d.set(dirFilter, forKey: "dirFilter") } }
    @Published var volume: Double { didSet { d.set(volume, forKey: "volume") } }
    @Published var keepScreenOn: Bool { didSet { d.set(keepScreenOn, forKey: "keepScreenOn") } }
    @Published var powerSave: Bool { didSet { d.set(powerSave, forKey: "powerSave") } }
    // 時速校正：0 不校正、1 加固定時速、2 加百分比
    @Published var calMode: Int { didSet { d.set(calMode, forKey: "calMode") } }
    @Published var calValue: Int { didSet { d.set(calValue, forKey: "calValue") } }
    @Published var judgeCalibrated: Bool { didSet { d.set(judgeCalibrated, forKey: "judgeCalibrated") } }
    // 提醒時機：第一次（公尺，0 = 依車速自動）、第二次（0 = 不提醒）、通過時響一聲
    @Published var firstAlert: Int { didSet { d.set(firstAlert, forKey: "firstAlert") } }
    @Published var secondAlert: Int { didSet { d.set(secondAlert, forKey: "secondAlert") } }
    @Published var passSound: Bool { didSet { d.set(passSound, forKey: "passSound") } }
    @Published var muted: Set<String> { didSet { d.set(Array(muted), forKey: "muted") } }
    @Published var limitOverrides: [String: Int] { didSet { d.set(limitOverrides, forKey: "limitOverrides") } }  // 照相機 id → 自己改的速限

    init() {
        let d = UserDefaults.standard  // init 裡先用區域變數，避免存取尚未初始化的 self
        d.register(defaults: ["voice": false, "softUnder": true, "duckOnOver": true, "margin": 0,
                              "dirFilter": true, "volume": 0.8, "keepScreenOn": false, "powerSave": true,
                              "calMode": 0, "calValue": 5, "judgeCalibrated": true,
                              "firstAlert": 1000, "secondAlert": 500, "passSound": true])
        voice = d.bool(forKey: "voice")
        softUnder = d.bool(forKey: "softUnder")
        duckOnOver = d.bool(forKey: "duckOnOver")
        margin = d.integer(forKey: "margin")
        dirFilter = d.bool(forKey: "dirFilter")
        volume = d.double(forKey: "volume")
        keepScreenOn = d.bool(forKey: "keepScreenOn")
        powerSave = d.bool(forKey: "powerSave")
        calMode = d.integer(forKey: "calMode")
        calValue = d.integer(forKey: "calValue")
        judgeCalibrated = d.bool(forKey: "judgeCalibrated")
        firstAlert = d.integer(forKey: "firstAlert")
        secondAlert = d.integer(forKey: "secondAlert")
        passSound = d.bool(forKey: "passSound")
        muted = Set(d.stringArray(forKey: "muted") ?? [])
        limitOverrides = (d.dictionary(forKey: "limitOverrides") as? [String: Int]) ?? [:]
    }
}

struct HistoryItem: Identifiable, Codable {
    var id = UUID()
    let camera: Camera
    let time: Date
}

enum ReportKind: String, Codable {
    case wrong, missed, note
    var label: String {
        switch self {
        case .wrong: return "誤叫"
        case .missed: return "漏叫"
        case .note: return "記錄"
        }
    }
}

struct ReportItem: Identifiable, Codable {
    var id = UUID()
    let time: Date
    let kind: ReportKind
    let note: String?
    let camera: Camera?
    let lat: Double?
    let lon: Double?
}

enum PowerMode: String {
    case high, low, parked
    var label: String {
        switch self {
        case .high: return "高精度"
        case .low: return "省電（附近沒有照相機）"
        case .parked: return "停車省電"
        }
    }
}

/// GPS（背景也持續）＋判斷＋提醒＋紀錄＋省電
final class Driver: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var running = false
    @Published private(set) var kmh: Double = 0        // 畫面顯示（校正後）
    @Published private(set) var rawKmh: Double = 0     // GPS 原始時速
    @Published private(set) var accuracy: Double = -1
    @Published private(set) var display: Tracker.Display?
    @Published private(set) var authDenied = false
    @Published private(set) var history: [HistoryItem] = []
    @Published private(set) var reports: [ReportItem] = []
    @Published private(set) var powerMode: PowerMode = .high

    let store: CameraStore
    let settings: AppSettings
    let log: TripLog
    let custom: CustomStore
    let player = AlertPlayer()
    private let manager = CLLocationManager()
    private let tracker = Tracker()
    private var motion = MotionEstimator()
    private var wantRunning = false
    private var bgSession: AnyObject?
    private var lastLocation: CLLocation?
    private var lastHeading: Double?

    // 省電
    private var slowSince: Date?
    private var parkedAt: CLLocation?
    private var modeSince = Date()
    private var modeSeconds: [String: Double] = [:]
    private var lastBatteryLog = Date.distantPast
    private var nearLogged: [String: Date] = [:]
    private var tripAlerts = 0
    private var recent: [(t: Date, lat: Double, lon: Double, heading: Double?, kmh: Double)] = []   // 最近 30 秒，新增照相機回推位置用

    init(store: CameraStore, settings: AppSettings, log: TripLog, custom: CustomStore) {
        self.store = store
        self.settings = settings
        self.log = log
        self.custom = custom
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.pausesLocationUpdatesAutomatically = false
        applyMode(.high)
        let ud = UserDefaults.standard
        if let d = ud.data(forKey: "history"), let h = try? JSONDecoder().decode([HistoryItem].self, from: d) { history = h }
        if let d = ud.data(forKey: "reports"), let rp = try? JSONDecoder().decode([ReportItem].self, from: d) { reports = rp }
    }

    // MARK: 開始／停止

    func start() {
        wantRunning = true
        store.refreshIfStale()
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()   // 同意後在下面的 callback 開始
        case .denied, .restricted: authDenied = true; wantRunning = false
        default: begin()
        }
    }

    private func begin() {
        guard !running else { return }
        authDenied = false
        manager.allowsBackgroundLocationUpdates = true      // 鎖螢幕、切到別的 App 也繼續
        manager.showsBackgroundLocationIndicator = true
        if #available(iOS 17.0, *) { bgSession = CLBackgroundActivitySession() }
        motion = MotionEstimator()
        tracker.reset()
        slowSince = nil
        parkedAt = nil
        modeSeconds = [:]
        modeSince = Date()
        tripAlerts = 0
        applyMode(.high)
        manager.startUpdatingLocation()
        running = true
        let v = Bundle.main.infoDictionary
        log.begin(["version": "\(v?["CFBundleShortVersionString"] as? String ?? "?")(\(v?["CFBundleVersion"] as? String ?? "?"))",
                   "cams": store.cameras.count, "dataChanged": store.changed,
                   "settings": ["voice": settings.voice, "softUnder": settings.softUnder, "margin": settings.margin,
                                "dirFilter": settings.dirFilter, "powerSave": settings.powerSave,
                                "muted": settings.muted.count, "calMode": settings.calMode, "calValue": settings.calValue,
                                "judgeCalibrated": settings.judgeCalibrated, "firstAlert": settings.firstAlert,
                                "secondAlert": settings.secondAlert, "passSound": settings.passSound] as [String: Any]])
        logBattery(force: true)
    }

    func stop() {
        wantRunning = false
        guard running else { return }
        accumulateModeTime()
        logBattery(force: true)
        log.end(["alerts": tripAlerts, "modeMinutes": modeSeconds.mapValues { rnd($0 / 60, 1) }])
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        if #available(iOS 17.0, *) { (bgSession as? CLBackgroundActivitySession)?.invalidate() }
        bgSession = nil
        tracker.reset()
        display = nil
        kmh = 0
        running = false
    }

    func mute(_ cam: Camera) { settings.muted.insert(cam.id) }

    func toggleMute(_ cam: Camera) {
        if settings.muted.contains(cam.id) { settings.muted.remove(cam.id) } else { settings.muted.insert(cam.id) }
        log.write("mute", ["cam": camInfo(cam), "muted": settings.muted.contains(cam.id)])
    }

    /// 官方資料＋我新增的，套用自己改的速限
    func allCameras() -> [Camera] {
        let ov = settings.limitOverrides
        let all = store.cameras + custom.items.map { $0.camera }
        guard !ov.isEmpty else { return all }
        return all.map { c in
            guard let l = ov[c.id] else { return c }
            return Camera(lat: c.lat, lon: c.lon, limit: l, heading: c.heading, axis: c.axis, address: c.address, rawDirection: c.rawDirection)
        }
    }

    /// 清單顯示用：照相機 id → 地址
    func cameraName(_ id: String) -> String {
        if let c = (store.cameras + custom.items.map { $0.camera }).first(where: { $0.id == id }) {
            return c.address + (c.rawDirection.isEmpty ? "" : "（\(c.rawDirection)）")
        }
        return "資料已更新，找不到這個點（\(id)）"
    }

    /// 沒改過之前的速限（官方或我新增時設定的）
    func originalLimit(_ id: String) -> Int? {
        (store.cameras + custom.items.map { $0.camera }).first(where: { $0.id == id })?.limit
    }

    /// 匯出紀錄時一併附上：我新增的照相機、不準、改過的速限
    func snapshot() -> [String: Any] {
        let f = ISO8601DateFormatter()
        return ["custom": custom.items.map { c -> [String: Any] in
                    ["lat": c.lat, "lon": c.lon, "heading": c.heading ?? -1, "limit": c.limit, "road": c.road,
                     "created": f.string(from: c.created)] },
                "muted": settings.muted.sorted(), "limitOverrides": settings.limitOverrides]
    }

    // MARK: 新增照相機（Siri：「測速照相機」「測速提醒漏叫」）

    /// 在剛剛經過的地方新增照相機；回傳 Siri 要唸的話
    func addCameraHere() -> String {
        let now = Date()
        let target = now.addingTimeInterval(-3)   // Siri 反應約 2～3 秒，往回推
        var lat: Double, lon: Double, heading: Double?, speed: Double
        if let fix = recent.min(by: { abs($0.t.timeIntervalSince(target)) < abs($1.t.timeIntervalSince(target)) }),
           now.timeIntervalSince(fix.t) < 30 {
            lat = fix.lat; lon = fix.lon; heading = fix.heading; speed = fix.kmh
        } else if let l = lastLocation ?? manager.location {
            lat = l.coordinate.latitude; lon = l.coordinate.longitude; heading = lastHeading; speed = rawKmh
        } else {
            _ = report(.missed, note: "新增失敗：沒有位置")
            return "抓不到目前位置，沒有新增。請確認定位已開啟。"
        }
        if speed < 10 { heading = nil }   // 停著時方向不可靠：雙向都提醒

        // 附近 200 公尺內有同方向的官方照相機
        let near = store.cameras
            .map { (cam: $0, d: Geo.distance(lat, lon, $0.lat, $0.lon)) }
            .filter { $0.d < 200 && (heading == nil || Tracker.dirCheck($0.cam, heading: heading!).ok) }
            .min { $0.d < $1.d }
        if let n = near, settings.muted.contains(n.cam.id) {
            // 之前被標成不準 → 直接恢復提醒
            settings.muted.remove(n.cam.id)
            _ = report(.missed, note: "恢復提醒：\(n.cam.address)")
            return "已恢復提醒：\(n.cam.address)。之前被標為不準。"
        }
        if custom.items.contains(where: { now.timeIntervalSince($0.created) < 120 && Geo.distance(lat, lon, $0.lat, $0.lon) < 200 }) {
            return "剛剛已經新增過這裡的照相機了。"
        }
        var item = CustomCamera(lat: rnd(lat, 6), lon: rnd(lon, 6), heading: heading.map { rnd($0, 0) },
                                limit: near?.cam.limit ?? 0, created: now, road: "",
                                trail: log.trailSnapshot().map { [$0[1], $0[2]] })
        custom.add(item)
        _ = report(.missed, note: "新增照相機" + (near.map { "（附近 \(Int($0.d)) 公尺有官方照相機：\($0.cam.address)）" } ?? ""))
        log.write("custom_add", ["id": item.id.uuidString, "lat": item.lat, "lon": item.lon, "heading": item.heading ?? -1,
                                 "limit": item.limit, "nearOfficial": near.map { camInfo($0.cam) } ?? [:]])
        CustomStore.lookupRoad(lat: item.lat, lon: item.lon) { [weak self] road in
            item.road = road
            self?.custom.update(item)
        }
        return "已新增照相機，下次經過會提醒。停車後可以在設定查看或刪除。"
    }

    func test(_ kind: AlertKind) {
        let dist: Double? = kind == .notice ? 1000 : (kind == .over ? 500 : nil)
        player.play(kind, limit: 60, distance: dist, voice: settings.voice, volume: Float(settings.volume),
                    duck: kind == .over && settings.duckOnOver)
    }

    /// GPS 時速 → 和車上時速表一致的時速（設定的校正；低速不校正）
    func calibrated(_ raw: Double) -> Double {
        guard raw >= 5 else { return raw }
        switch settings.calMode {
        case 1: return max(0, raw + Double(settings.calValue))
        case 2: return max(0, raw * (1 + Double(settings.calValue) / 100))
        default: return raw
        }
    }

    // MARK: 語音回報（Siri）

    /// 記錄一筆回報，回傳 Siri 要唸的話
    func report(_ kind: ReportKind, note: String? = nil) -> String {
        let loc = lastLocation ?? manager.location
        var camera: Camera?
        if kind == .wrong, let h = history.first, Date().timeIntervalSince(h.time) < 180 { camera = h.camera }
        let item = ReportItem(time: Date(), kind: kind, note: note, camera: camera,
                              lat: loc?.coordinate.latitude, lon: loc?.coordinate.longitude)
        reports.insert(item, at: 0)
        if reports.count > 100 { reports.removeLast() }
        save(reports, "reports")

        var f: [String: Any] = ["kind": kind.rawValue, "kmh": rnd(kmh, 0), "running": running, "trail": log.trailSnapshot()]
        if let n = note { f["note"] = n }
        if let l = loc { f["lat"] = rnd(l.coordinate.latitude, 6); f["lon"] = rnd(l.coordinate.longitude, 6); f["acc"] = rnd(l.horizontalAccuracy, 0) }
        if let h = lastHeading { f["heading"] = rnd(h, 0) }
        if let c = camera { f["cam"] = camInfo(c) }
        if let h = history.first { f["lastAlert"] = ["cam": camInfo(h.camera), "secondsAgo": rnd(Date().timeIntervalSince(h.time), 0)] as [String: Any] }
        log.write("report", f)

        switch kind {
        case .wrong:
            if let c = camera { return "已記錄誤叫：\(c.address)" }
            return "已記錄誤叫。最近三分鐘沒有提醒，先記下目前位置。"
        case .missed: return "已記錄漏叫的位置。"
        case .note: return "已記錄：\(note ?? "")"
        }
    }

    func clearReports() { reports = []; save(reports, "reports") }

    // MARK: CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        switch m.authorizationStatus {
        case .denied, .restricted:
            authDenied = true
            if running { stop() }
        case .authorizedWhenInUse, .authorizedAlways:
            authDenied = false
            if wantRunning { begin() }
        default: break
        }
    }

    func locationManager(_ m: CLLocationManager, didFailWithError error: Error) {}

    func locationManager(_ m: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard running, let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        let c = loc.coordinate
        let t = loc.timestamp.timeIntervalSince1970
        let mv = motion.feed(lat: c.latitude, lon: c.longitude, t: t, speed: loc.speed, course: loc.course)
        lastLocation = loc
        lastHeading = mv.heading
        rawKmh = mv.kmh
        kmh = calibrated(mv.kmh)
        recent.append((t: loc.timestamp, lat: c.latitude, lon: c.longitude, heading: mv.heading, kmh: mv.kmh))
        while let f = recent.first, loc.timestamp.timeIntervalSince(f.t) > 30 { recent.removeFirst() }
        let cams = allCameras()
        let judgeKmh = settings.judgeCalibrated ? kmh : mv.kmh   // 超速判定用哪一個時速
        accuracy = loc.horizontalAccuracy
        log.addTrail(t: t, lat: c.latitude, lon: c.longitude, kmh: mv.kmh, heading: mv.heading, acc: loc.horizontalAccuracy)

        tracker.muted = settings.muted
        var opts = TrackerOptions()
        opts.dirFilter = settings.dirFilter
        opts.margin = Double(settings.margin)
        opts.softUnder = settings.softUnder
        opts.firstDistance = settings.firstAlert > 0 ? Double(settings.firstAlert) : nil
        opts.secondDistance = settings.secondAlert > 0 ? Double(settings.secondAlert) : nil
        opts.range = max(1200, Double(settings.firstAlert) + 300)
        let pos = Position(lat: c.latitude, lon: c.longitude, heading: mv.heading, kmh: judgeKmh, accuracy: loc.horizontalAccuracy)
        let res = tracker.update(pos, cams: cams, opts: opts, now: loc.timestamp)
        display = tracker.display

        for cam in res.newCameras {
            history.insert(HistoryItem(camera: cam, time: Date()), at: 0)
            if history.count > 50 { history.removeLast() }
        }
        if !res.newCameras.isEmpty { save(history, "history") }
        if let ev = res.alert {
            tripAlerts += 1
            player.play(ev.kind, limit: ev.camera.limit, distance: ev.distance, voice: settings.voice,
                        volume: Float(settings.volume), duck: ev.kind == .over && settings.duckOnOver)
            var f = posInfo(pos)
            f["kind"] = ev.kind.rawValue
            f["say"] = rnd(ev.distance, 0)
            f["rawKmh"] = rnd(mv.kmh, 0)
            f["cam"] = camInfo(ev.camera)
            f["eval"] = evalInfo(ev.eval)
            log.write("alert", f)
        }
        for p in res.passed {
            log.write("passed", ["cam": camInfo(p.camera), "minD": rnd(p.minD, 0)])
        }
        // 通過照相機時響一聲（同一時間有其他提醒時讓提醒優先）
        if settings.passSound, res.alert == nil, res.passed.contains(where: { $0.minD < 150 }) {
            player.play(.passed, limit: 0, voice: settings.voice, volume: Float(settings.volume), duck: false)
        }
        logNearNoAlert(pos, cams: cams, now: loc.timestamp)
        updatePower(loc, cams: cams)
        logBattery(force: false)
    }

    // MARK: 紀錄

    /// 身旁 60 公尺內有照相機、卻沒提醒過：記下判斷原因（找漏叫用）
    private func logNearNoAlert(_ pos: Position, cams: [Camera], now: Date) {
        guard pos.kmh >= 8, powerMode == .high else { return }
        for n in tracker.nearby(cams, pos, radius: 60, dirFilter: settings.dirFilter) where !tracker.wasAlerted(n.cam.id) {
            if let t = nearLogged[n.cam.id], now.timeIntervalSince(t) < 300 { continue }
            nearLogged[n.cam.id] = now
            var f = posInfo(pos)
            f["cam"] = camInfo(n.cam)
            f["eval"] = evalInfo(n.e)
            f["muted"] = settings.muted.contains(n.cam.id)
            log.write("near_no_alert", f)
        }
    }

    private func logBattery(force: Bool) {
        guard force || Date().timeIntervalSince(lastBatteryLog) >= 600 else { return }
        lastBatteryLog = Date()
        accumulateModeTime()
        let minutes = modeSeconds.mapValues { rnd($0 / 60, 1) }
        let mode = powerMode.rawValue
        Task { @MainActor in
            let dev = UIDevice.current
            dev.isBatteryMonitoringEnabled = true
            let state: String
            switch dev.batteryState {
            case .charging: state = "charging"
            case .full: state = "full"
            case .unplugged: state = "unplugged"
            default: state = "unknown"
            }
            self.log.write("battery", ["level": rnd(Double(dev.batteryLevel) * 100, 0), "state": state,
                                       "lowPower": ProcessInfo.processInfo.isLowPowerModeEnabled,
                                       "mode": mode, "modeMinutes": minutes])
        }
    }

    private func camInfo(_ c: Camera) -> [String: Any] {
        ["id": c.id, "addr": c.address, "dir": c.rawDirection, "limit": c.limit,
         "heading": c.heading ?? -1, "axis": c.axis ?? -1]
    }

    private func posInfo(_ p: Position) -> [String: Any] {
        ["lat": rnd(p.lat, 6), "lon": rnd(p.lon, 6), "kmh": rnd(p.kmh, 0), "heading": rnd(p.heading ?? -1, 0), "acc": rnd(p.accuracy, 0)]
    }

    private func evalInfo(_ e: Tracker.Eval) -> [String: Any] {
        ["d": rnd(e.d, 0), "along": rnd(e.along, 0), "cross": rnd(e.cross, 0), "ahead": e.ahead, "dirOk": e.dirOk,
         "dirDiff": rnd(e.dirDiff ?? -1, 0)]
    }

    private func save<T: Encodable>(_ v: T, _ key: String) {
        if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: key) }
    }

    // MARK: 省電

    /// 附近（依車速約 2 分鐘、至少 3 公里）沒有照相機時降低 GPS 精準度；停車 5 分鐘以上更省電
    private func updatePower(_ loc: CLLocation, cams: [Camera]) {
        guard settings.powerSave, !cams.isEmpty else { setMode(.high); return }
        let now = loc.timestamp
        if rawKmh < 3 { if slowSince == nil { slowSince = now } } else { slowSince = nil }
        if powerMode == .parked {
            let moved = parkedAt.map { loc.distance(from: $0) > 150 } ?? true
            if rawKmh <= 10 && !moved { return }
        } else if let s = slowSince, now.timeIntervalSince(s) > 300 {
            parkedAt = loc
            setMode(.parked)
            return
        }
        let need = max(3000, rawKmh / 3.6 * 120, Double(settings.firstAlert) + 1500)
        let near = Tracker.nearestDistance(cams, lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, within: need + 1000)
        if let n = near, n < need {
            setMode(.high)
        } else if near == nil {
            setMode(.low)
        } else if powerMode == .parked {
            setMode(.high)
        }
    }

    private func setMode(_ m: PowerMode) {
        guard m != powerMode else { return }
        accumulateModeTime()
        log.write("power", ["from": powerMode.rawValue, "to": m.rawValue, "kmh": rnd(kmh, 0)])
        applyMode(m)
    }

    private func applyMode(_ m: PowerMode) {
        powerMode = m
        switch m {
        case .high:
            manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            manager.distanceFilter = kCLDistanceFilterNone
        case .low:
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = 50
        case .parked:
            manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
            manager.distanceFilter = 100
        }
    }

    private func accumulateModeTime() {
        let now = Date()
        if running { modeSeconds[powerMode.rawValue, default: 0] += now.timeIntervalSince(modeSince) }
        modeSince = now
    }
}
