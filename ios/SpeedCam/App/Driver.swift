import CoreLocation
import Foundation
import UIKit

/// 全 App 共用的物件（Siri 指令也從這裡拿）
final class AppModel {
    static let shared = AppModel()
    let settings: AppSettings
    let store: CameraStore
    let log: TripLog
    let driver: Driver
    private init() {
        let s = AppSettings(), st = CameraStore(), l = TripLog()
        settings = s
        store = st
        log = l
        driver = Driver(store: st, settings: s, log: l)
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
    @Published var muted: Set<String> { didSet { d.set(Array(muted), forKey: "muted") } }

    init() {
        let d = UserDefaults.standard  // init 裡先用區域變數，避免存取尚未初始化的 self
        d.register(defaults: ["voice": false, "softUnder": true, "duckOnOver": true, "margin": 0,
                              "dirFilter": true, "volume": 0.8, "keepScreenOn": false, "powerSave": true])
        voice = d.bool(forKey: "voice")
        softUnder = d.bool(forKey: "softUnder")
        duckOnOver = d.bool(forKey: "duckOnOver")
        margin = d.integer(forKey: "margin")
        dirFilter = d.bool(forKey: "dirFilter")
        volume = d.double(forKey: "volume")
        keepScreenOn = d.bool(forKey: "keepScreenOn")
        powerSave = d.bool(forKey: "powerSave")
        muted = Set(d.stringArray(forKey: "muted") ?? [])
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
    @Published private(set) var kmh: Double = 0
    @Published private(set) var accuracy: Double = -1
    @Published private(set) var display: Tracker.Display?
    @Published private(set) var authDenied = false
    @Published private(set) var history: [HistoryItem] = []
    @Published private(set) var reports: [ReportItem] = []
    @Published private(set) var powerMode: PowerMode = .high

    let store: CameraStore
    let settings: AppSettings
    let log: TripLog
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

    init(store: CameraStore, settings: AppSettings, log: TripLog) {
        self.store = store
        self.settings = settings
        self.log = log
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
                                "muted": settings.muted.count] as [String: Any]])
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

    func test(_ kind: AlertKind) {
        player.play(kind, limit: 60, voice: settings.voice, volume: Float(settings.volume),
                    duck: kind == .over && settings.duckOnOver)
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
        kmh = mv.kmh
        accuracy = loc.horizontalAccuracy
        log.addTrail(t: t, lat: c.latitude, lon: c.longitude, kmh: mv.kmh, heading: mv.heading, acc: loc.horizontalAccuracy)

        tracker.muted = settings.muted
        var opts = TrackerOptions()
        opts.dirFilter = settings.dirFilter
        opts.margin = Double(settings.margin)
        opts.softUnder = settings.softUnder
        let pos = Position(lat: c.latitude, lon: c.longitude, heading: mv.heading, kmh: mv.kmh, accuracy: loc.horizontalAccuracy)
        let res = tracker.update(pos, cams: store.cameras, opts: opts, now: loc.timestamp)
        display = tracker.display

        for cam in res.newCameras {
            history.insert(HistoryItem(camera: cam, time: Date()), at: 0)
            if history.count > 50 { history.removeLast() }
        }
        if !res.newCameras.isEmpty { save(history, "history") }
        if let ev = res.alert {
            tripAlerts += 1
            player.play(ev.kind, limit: ev.camera.limit, voice: settings.voice, volume: Float(settings.volume),
                        duck: ev.kind == .over && settings.duckOnOver)
            var f = posInfo(pos)
            f["kind"] = ev.kind.rawValue
            f["cam"] = camInfo(ev.camera)
            f["eval"] = evalInfo(ev.eval)
            log.write("alert", f)
        }
        for p in res.passed {
            log.write("passed", ["cam": camInfo(p.camera), "minD": rnd(p.minD, 0)])
        }
        logNearNoAlert(pos, now: loc.timestamp)
        updatePower(loc)
        logBattery(force: false)
    }

    // MARK: 紀錄

    /// 身旁 60 公尺內有照相機、卻沒提醒過：記下判斷原因（找漏叫用）
    private func logNearNoAlert(_ pos: Position, now: Date) {
        guard pos.kmh >= 8, powerMode == .high else { return }
        for n in tracker.nearby(store.cameras, pos, radius: 60, dirFilter: settings.dirFilter) where !tracker.wasAlerted(n.cam.id) {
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
    private func updatePower(_ loc: CLLocation) {
        guard settings.powerSave, !store.cameras.isEmpty else { setMode(.high); return }
        let now = loc.timestamp
        if kmh < 3 { if slowSince == nil { slowSince = now } } else { slowSince = nil }
        if powerMode == .parked {
            let moved = parkedAt.map { loc.distance(from: $0) > 150 } ?? true
            if kmh <= 10 && !moved { return }
        } else if let s = slowSince, now.timeIntervalSince(s) > 300 {
            parkedAt = loc
            setMode(.parked)
            return
        }
        let need = max(3000, kmh / 3.6 * 120)
        let near = Tracker.nearestDistance(store.cameras, lat: loc.coordinate.latitude, lon: loc.coordinate.longitude, within: need + 1000)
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
