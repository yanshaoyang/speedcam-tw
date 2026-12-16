import CoreLocation
import Foundation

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
    @Published var muted: Set<String> { didSet { d.set(Array(muted), forKey: "muted") } }

    init() {
        let d = UserDefaults.standard  // init 裡先用區域變數，避免存取尚未初始化的 self
        d.register(defaults: ["voice": false, "softUnder": true, "duckOnOver": true, "margin": 0,
                              "dirFilter": true, "volume": 0.8, "keepScreenOn": false])
        voice = d.bool(forKey: "voice")
        softUnder = d.bool(forKey: "softUnder")
        duckOnOver = d.bool(forKey: "duckOnOver")
        margin = d.integer(forKey: "margin")
        dirFilter = d.bool(forKey: "dirFilter")
        volume = d.double(forKey: "volume")
        keepScreenOn = d.bool(forKey: "keepScreenOn")
        muted = Set(d.stringArray(forKey: "muted") ?? [])
    }
}

struct HistoryItem: Identifiable {
    let id = UUID()
    let camera: Camera
    let time: Date
}

/// GPS（背景也持續）＋判斷＋提醒
final class Driver: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var running = false
    @Published private(set) var kmh: Double = 0
    @Published private(set) var accuracy: Double = -1
    @Published private(set) var display: Tracker.Display?
    @Published private(set) var authDenied = false
    @Published private(set) var history: [HistoryItem] = []

    let store: CameraStore
    let settings: AppSettings
    let player = AlertPlayer()
    private let manager = CLLocationManager()
    private let tracker = Tracker()
    private var motion = MotionEstimator()
    private var wantRunning = false
    private var bgSession: AnyObject?

    init(store: CameraStore, settings: AppSettings) {
        self.store = store
        self.settings = settings
        super.init()
        manager.delegate = self
        manager.activityType = .automotiveNavigation
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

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
        manager.startUpdatingLocation()
        running = true
    }

    func stop() {
        wantRunning = false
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
        let mv = motion.feed(lat: c.latitude, lon: c.longitude, t: loc.timestamp.timeIntervalSince1970,
                             speed: loc.speed, course: loc.course)
        kmh = mv.kmh
        accuracy = loc.horizontalAccuracy
        tracker.muted = settings.muted
        var opts = TrackerOptions()
        opts.dirFilter = settings.dirFilter
        opts.margin = Double(settings.margin)
        opts.softUnder = settings.softUnder
        let r = tracker.update(Position(lat: c.latitude, lon: c.longitude, heading: mv.heading, kmh: mv.kmh,
                                        accuracy: loc.horizontalAccuracy),
                               cams: store.cameras, opts: opts, now: loc.timestamp)
        display = tracker.display
        if let cam = r.newCamera {
            history.insert(HistoryItem(camera: cam, time: Date()), at: 0)
            if history.count > 30 { history.removeLast() }
        }
        if let kind = r.alert, let cam = tracker.display?.camera {
            player.play(kind, limit: cam.limit, voice: settings.voice, volume: Float(settings.volume),
                        duck: kind == .over && settings.duckOnOver)
        }
    }
}
