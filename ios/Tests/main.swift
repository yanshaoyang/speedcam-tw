// 判斷邏輯測試（和網頁版 tests/core.test.js、tests/e2e.js 同樣情境）
// 執行：swiftc ios/SpeedCam/Core/SpeedCore.swift ios/Tests/main.swift -o /tmp/coretests && /tmp/coretests
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String, line: Int = #line) {
    if !ok { failures += 1; print("失敗（第 \(line) 行）：\(msg)") }
}
func N(_ m: Double) -> Double { 25.0 + m / 111195 }
func E(_ m: Double) -> Double { 121.5 + m / (111195 * cos(25 * Double.pi / 180)) }
func cam(_ lat: Double, _ lon: Double, _ lim: Int, _ h: Double?, _ name: String) -> Camera {
    Camera(lat: lat, lon: lon, limit: lim, heading: h, address: name, rawDirection: "")
}

// 1. 找前方同方向的照相機
let pos = Position(lat: 25.0, lon: 121.5, heading: 0, kmh: 60, accuracy: 8)
let same = cam(N(500), 121.5, 60, 0, "同方向")
let opposite = cam(N(300), 121.5, 60, 180, "對向")
let parallel = cam(N(400), E(250), 60, 0, "平行道路")
let behind = cam(N(-200), 121.5, 60, 0, "後方")
let both = cam(N(800), E(20), 50, nil, "雙向")
let t = Tracker()
let opts = TrackerOptions()
let now = Date()
check(t.findNext([opposite, parallel, behind, both, same], pos, opts, now: now)?.cam.address == "同方向", "同方向")
check(abs((t.findNext([same], pos, opts, now: now)?.d ?? 0) - 500) < 2, "距離 500")
check(t.findNext([opposite, parallel, behind, both], pos, opts, now: now)?.cam.address == "雙向", "雙向")
check(t.findNext([opposite, parallel, behind], pos, opts, now: now) == nil, "對向／平行／後方都不算")
var noDir = TrackerOptions(); noDir.dirFilter = false
check(t.findNext([opposite], pos, noDir, now: now)?.cam.address == "對向", "關掉方向過濾")
t.muted = [same.id]
check(t.findNext([same], pos, opts, now: now) == nil, "標為不準")
t.muted = []
check(t.findNext([cam(N(500), 121.5, 60, 60, "彎道")], pos, opts, now: now) != nil, "方向差 60 度仍算")
check(t.findNext([cam(N(500), 121.5, 60, 100, "轉角")], pos, opts, now: now) == nil, "方向差 100 度不算")
check(Tracker.alertDistance(30) == 300 && Tracker.alertDistance(80) == 640 && Tracker.alertDistance(130) == 1000, "提醒距離")
check(Tracker.isOver(61, 60, 0) && !Tracker.isOver(60, 60, 0) && !Tracker.isOver(65, 60, 5) && !Tracker.isOver(99, 0, 0), "超速判定")
check(same.id == "25.00450,121.50000,0", "id 格式 \(same.id)")

// 2. 模擬開車：A 在 2000m（速限 60 同方向）、B 在 1000m（對向）、C 在 4000m（速限 80 雙向）
let cams = [cam(N(2000), 121.5, 60, 0, "A"), cam(N(1000), 121.5, 50, 180, "B"), cam(N(4000), 121.5, 80, nil, "C")]
let tr = Tracker()
var motion = MotionEstimator()
var alerts: [String] = []
var m = 0.0, sec = 1_000_000.0
func drive(to: Double, kmh: Double) {
    while m < to {
        let mv = motion.feed(lat: N(m), lon: 121.5, t: sec, speed: kmh / 3.6, course: 0)
        let r = tr.update(Position(lat: N(m), lon: 121.5, heading: mv.heading, kmh: mv.kmh, accuracy: 8),
                          cams: cams, opts: TrackerOptions(), now: Date(timeIntervalSince1970: sec))
        if let a = r.alert { alerts.append("\(a == .over ? "over" : "notice"):\(tr.display?.camera.address ?? "?")") }
        m += kmh / 3.6; sec += 1
    }
}
drive(to: 1000, kmh: 70)
check(alerts.isEmpty, "對向的 B 不該提醒：\(alerts)")
drive(to: 2300, kmh: 70)
check(alerts == ["over:A", "over:A"], "超速經過 A 應警告兩次：\(alerts)")
drive(to: 4200, kmh: 60)
check(alerts == ["over:A", "over:A", "notice:C"], "守速經過 C 輕提醒一次：\(alerts)")

// 3. 讀資料格式
let json = #"{"changed":"2026-12-17 03:17","source":"x","cams":[[25.1,121.5,60,0,"臺北市 某路","南向北"],[25.2,121.6,0,-1,"新北市","雙向"]]}"#
let parsed = CameraData.parse(json.data(using: .utf8)!)
check(parsed?.cams.count == 2 && parsed?.cams[0].heading == 0 && parsed?.cams[1].heading == nil && parsed?.changed == "2026-12-17 03:17", "解析 cameras.json")

print(failures == 0 ? "邏輯測試全部通過" : "邏輯測試失敗 \(failures) 項")
exit(failures == 0 ? 0 : 1)
