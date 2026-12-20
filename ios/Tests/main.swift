// 判斷邏輯測試（和網頁版 tests/core.test.js、tests/e2e.js 同樣情境）
// 執行：swiftc ios/SpeedCam/Core/SpeedCore.swift ios/Tests/main.swift -o /tmp/coretests && /tmp/coretests
import Foundation

var failures = 0
func check(_ ok: Bool, _ msg: String, line: Int = #line) {
    if !ok { failures += 1; print("失敗（第 \(line) 行）：\(msg)") }
}
func N(_ m: Double) -> Double { 25.0 + m / 111195 }
func E(_ m: Double) -> Double { 121.5 + m / (111195 * cos(25 * Double.pi / 180)) }
func cam(_ lat: Double, _ lon: Double, _ lim: Int, _ h: Double?, _ name: String, axis: Double? = nil) -> Camera {
    Camera(lat: lat, lon: lon, limit: lim, heading: h, axis: axis, address: name, rawDirection: "")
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
        if let a = r.alert { alerts.append("\(a.kind == .over ? "over" : "notice"):\(a.camera.address)") }
        m += kmh / 3.6; sec += 1
    }
}
drive(to: 1000, kmh: 70)
check(alerts.isEmpty, "對向的 B 不該提醒：\(alerts)")
drive(to: 2300, kmh: 70)
check(alerts == ["over:A", "over:A"], "超速經過 A 應警告兩次：\(alerts)")
drive(to: 4200, kmh: 60)
check(alerts == ["over:A", "over:A", "notice:C"], "守速經過 C 輕提醒一次：\(alerts)")

// 3. 讀資料格式（1.0 的 6 欄與 1.1 的 7 欄都能讀）
let json = #"{"changed":"2026-12-17 03:17","source":"x","cams":[[25.1,121.5,60,0,"臺北市 某路","南向北"],[25.2,121.6,0,-1,"新北市","南北雙向",0],[25.3,121.7,50,-1,"x","雙向",-1]]}"#
let parsed = CameraData.parse(json.data(using: .utf8)!)
check(parsed?.cams.count == 3 && parsed?.cams[0].heading == 0 && parsed?.cams[0].axis == nil
      && parsed?.cams[1].heading == nil && parsed?.cams[1].axis == 0 && parsed?.cams[2].axis == nil
      && parsed?.changed == "2026-12-17 03:17", "解析 cameras.json")

// 4. 南北雙向：往北開提醒，往東開（橫向道路）不提醒
let nsCam = cam(25.0, E(300), 50, nil, "南北雙向路口", axis: 0)
check(t.findNext([nsCam], Position(lat: 25.0, lon: 121.5, heading: 90, kmh: 60, accuracy: 8), opts, now: now) == nil, "南北雙向，往東開不提醒")
check(t.findNext([cam(N(300), 121.5, 50, nil, "南北雙向", axis: 0)], pos, opts, now: now) != nil, "南北雙向，往北開提醒")
check(t.findNext([cam(25.0, E(300), 50, nil, "東西雙向", axis: 90)], Position(lat: 25.0, lon: 121.5, heading: 270 - 180, kmh: 60, accuracy: 8), opts, now: now) != nil, "東西雙向，往東開提醒")

// 5. 誤判的照相機時有時無，不能把真正那支的確認次數歸零（1.0 的缺陷）
let real = cam(N(300), 121.5, 60, 0, "真的")
let fake = cam(N(150), E(20), 60, nil, "誤判")
let tr2 = Tracker()
var mm = 0.0, s2 = 2_000_000.0
var alerts2: [String] = []
for i in 0..<6 {   // 1.0 的邏輯在這 6 秒內，真的那支一次都不會叫
    let list = i % 2 == 0 ? [real, fake] : [real]
    let res = tr2.update(Position(lat: N(mm), lon: 121.5, heading: 0, kmh: 50, accuracy: 8), cams: list, opts: TrackerOptions(),
                         now: Date(timeIntervalSince1970: s2))
    if let a = res.alert { alerts2.append(a.camera.address) }
    mm += 50 / 3.6; s2 += 1
}
check(alerts2.contains("真的"), "時有時無的誤判點不影響真的照相機：\(alerts2)")

// 6. 省電用：最近照相機距離
check(abs((Tracker.nearestDistance(cams, lat: 25.0, lon: 121.5, within: 5000) ?? 0) - 1000) < 2, "最近照相機 1000 公尺")
check(Tracker.nearestDistance(cams, lat: 25.0, lon: 121.5, within: 500) == nil, "500 公尺內沒有")

// 7. 多段提醒（1.2）：1 公里、500 公尺各一次，通過時回報
func runStages(kmh: Double, start: Double = 0) -> [String] {
    var o = TrackerOptions(); o.firstDistance = 1000; o.secondDistance = 500; o.range = 1300
    let tk = Tracker()
    let c = cam(N(3000), 121.5, 110, 0, "國道")
    var mm = start, ss = 3_000_000.0, ev: [String] = []
    while mm < 3200 {
        let res = tk.update(Position(lat: N(mm), lon: 121.5, heading: 0, kmh: kmh, accuracy: 8), cams: [c], opts: o,
                            now: Date(timeIntervalSince1970: ss))
        if let a = res.alert { ev.append("\(a.kind.rawValue)@\(a.distance <= 150 ? "near" : String(Int(a.distance)))") }
        if !res.passed.isEmpty { ev.append("passed") }
        mm += kmh / 3.6; ss += 1
    }
    return ev
}
let underEv = runStages(kmh: 100)
check(underEv == ["notice@1000", "notice@500", "passed"], "守速：1 公里、500 公尺、通過：\(underEv)")
let overEv = runStages(kmh: 120)
check(overEv == ["over@1000", "over@500", "over@near", "passed"], "超速：1 公里、500 公尺、150 公尺內、通過：\(overEv)")
let lateEv = runStages(kmh: 100, start: 2600)
check(lateEv == ["notice@500", "passed"], "一開始就在 500 公尺內，只提醒一次：\(lateEv)")
var autoOpts = TrackerOptions(); autoOpts.secondDistance = 500
check(autoOpts.stageDistances(kmh: 50) == [400], "自動距離 400 公尺時，第二段 500 公尺不成立")
check(AlertKind.passed.rawValue == "passed", "通過事件")

// 8. 方向名稱（1.3）
check(Geo.directionName(0) == "往北" && Geo.directionName(44) == "往東北" && Geo.directionName(181) == "往南"
      && Geo.directionName(350) == "往北" && Geo.directionName(-90) == "往西", "方向名稱")

print(failures == 0 ? "邏輯測試全部通過" : "邏輯測試失敗 \(failures) 項")
exit(failures == 0 ? 0 : 1)
