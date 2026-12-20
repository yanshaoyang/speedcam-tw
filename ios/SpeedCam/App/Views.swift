import SwiftUI
import UIKit

@main
struct SpeedCamApp: App {
    private let model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model.settings)
                .environmentObject(model.store)
                .environmentObject(model.driver)
                .environmentObject(model.custom)
        }
    }
}

private let bg = Color(red: 0.04, green: 0.06, blue: 0.08)
private let cardBg = Color(red: 0.09, green: 0.13, blue: 0.16)
private let warnColor = Color(red: 0.95, green: 0.70, blue: 0.24)
private let overColor = Color(red: 0.90, green: 0.22, blue: 0.23)

struct ContentView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: CameraStore
    @EnvironmentObject var driver: Driver
    @Environment(\.scenePhase) private var phase
    @State private var showSettings = false

    var body: some View {
        ZStack {
            bg.ignoresSafeArea()
            VStack(spacing: 18) {
                if let msg = banner {
                    Text(msg).font(.subheadline).foregroundColor(warnColor)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12).background(Color(red: 0.23, green: 0.16, blue: 0.03)).cornerRadius(12)
                }
                if driver.running { runningView } else { startView }
                Spacer(minLength: 0)
                HStack {
                    Text(dataInfo).font(.footnote).foregroundColor(.gray)
                    Spacer()
                    Button("設定") { showSettings = true }.buttonStyle(.bordered)
                    if driver.running { Button("停止") { driver.stop() }.buttonStyle(.bordered) }
                }
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSettings) {
            SettingsView().environmentObject(settings).environmentObject(store).environmentObject(driver)
                .environmentObject(AppModel.shared.custom)
        }
        .onAppear { store.refreshIfStale() }
        .onChange(of: phase) { p in if p == .active { store.refreshIfStale() } }
        .onChange(of: driver.running) { _ in updateIdle() }
        .onChange(of: settings.keepScreenOn) { _ in updateIdle() }
    }

    private func updateIdle() {
        UIApplication.shared.isIdleTimerDisabled = driver.running && settings.keepScreenOn
    }

    private var banner: String? {
        if driver.authDenied { return "沒有定位權限：到 iPhone「設定 → 測速提醒 → 位置」改成「使用 App 期間」。" }
        if store.cameras.isEmpty { return "還沒有測速資料，請連上網路後到「設定」按「立即更新」。" }
        return store.lastError
    }

    private var dataInfo: String {
        store.cameras.isEmpty ? "無資料" : "\(store.cameras.count) 處 · 資料 \(String(store.changed.prefix(10)))"
    }

    private var startView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("測速照相提醒").font(.largeTitle.bold())
            Text("資料來源：警政署「測速執法設置點」，每天自動更新").foregroundColor(.gray)
            VStack(alignment: .leading, spacing: 8) {
                Text("• 出發前按「開始」，行車中請勿操作手機。")
                Text("• 開始後可以鎖螢幕、切到導航或音樂，會在背景繼續提醒（螢幕上方會出現藍色定位標示）。")
                Text("• 手機用藍牙連車上音響，提醒會從車上喇叭出來，音樂不會中斷。")
                Text("• 開車時遇到沒提醒的照相機，說「嘿 Siri，測速照相機」就會新增；誤叫時說「嘿 Siri，測速提醒誤叫」。")
                Text("• 開始後鎖螢幕最省電；附近沒有照相機時會自動降低 GPS 精準度。")
            }
            .font(.callout)
            Button { driver.start() } label: {
                Text("開始").font(.title.bold()).frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent).tint(.green)
            .padding(.top, 8)
        }
    }

    private var runningView: some View {
        VStack(spacing: 18) {
            VStack(spacing: 2) {
                Text(driver.accuracy < 0 ? "--" : "\(Int(driver.kmh.rounded()))")
                    .font(.system(size: 120, weight: .heavy, design: .rounded)).monospacedDigit()
                    .foregroundColor(driver.display?.over == true ? overColor : .white)
                Text(settings.calMode == 0 ? "km/h" : "km/h（已校正）").font(.title3).foregroundColor(.gray)
                Text(driver.powerMode == .high ? gpsText : "\(gpsText) · \(driver.powerMode.label)")
                    .font(.footnote).foregroundColor(.gray)
            }
            cameraCard
        }
    }

    private var gpsText: String {
        if driver.accuracy < 0 { return "等待 GPS…" }
        let a = Int(driver.accuracy.rounded())
        return driver.accuracy > 50 ? "GPS 訊號弱（±\(a) 公尺）" : "GPS ±\(a) 公尺"
    }

    private var cameraCard: some View {
        HStack(spacing: 18) {
            if let d = driver.display {
                ZStack {
                    Circle().fill(Color.white)
                    Circle().stroke(overColor, lineWidth: 11)
                    Text(d.camera.limit > 0 ? "\(d.camera.limit)" : "?").font(.system(size: 36, weight: .heavy)).foregroundColor(.black)
                }
                .frame(width: 96, height: 96)
                VStack(alignment: .leading, spacing: 4) {
                    Text(d.over ? "超速！請減速" : "前方測速照相").font(.title2.bold())
                    Text("\(Int((d.distance / 10).rounded()) * 10) 公尺").font(.system(size: 40, weight: .heavy)).monospacedDigit()
                    Text(d.camera.address + (d.camera.rawDirection.isEmpty ? "" : "（\(d.camera.rawDirection)）"))
                        .font(.footnote).foregroundColor(.gray).lineLimit(2)
                }
            } else {
                Text(store.cameras.isEmpty ? "沒有測速資料" : (driver.kmh < 8 ? "停車或低速中，暫不判斷" : "前方沒有測速照相"))
                    .font(.title3).foregroundColor(.gray)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(minHeight: 150)
        .background(driver.display?.over == true ? Color(red: 0.29, green: 0.05, blue: 0.06) : cardBg)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(cardStroke, lineWidth: driver.display == nil ? 0 : 3))
        .cornerRadius(20)
    }

    private var cardStroke: Color { driver.display?.over == true ? overColor : warnColor }
}

struct SettingsView: View {
    @EnvironmentObject var custom: CustomStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: CameraStore
    @EnvironmentObject var driver: Driver
    @Environment(\.dismiss) private var dismiss

    @State private var export: ExportFile?
    @State private var noLog = false
    private let dayFmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "M/d HH:mm"; return f }()

    var body: some View {
        NavigationStack {
            Form {
                Section("聲音") {
                    Picker("提示方式", selection: $settings.voice) {
                        Text("提示音").tag(false)
                        Text("語音").tag(true)
                    }
                    Picker("沒超速時", selection: $settings.softUnder) {
                        Text("輕輕提醒（音樂照放）").tag(true)
                        Text("不出聲").tag(false)
                    }
                    Toggle("超速警告時，音樂暫時變小聲", isOn: $settings.duckOnOver)
                    VStack(alignment: .leading) {
                        Text("提示音量")
                        Slider(value: $settings.volume, in: 0.1...1)
                    }
                    HStack {
                        Button("試聽：前方測速") { driver.test(.notice) }.buttonStyle(.bordered)
                        Spacer()
                        Button("試聽：超速") { driver.test(.over) }.buttonStyle(.bordered)
                    }
                }
                Section {
                    Picker("第一次提醒", selection: $settings.firstAlert) {
                        Text("依車速自動").tag(0)
                        Text("1.5 公里").tag(1500)
                        Text("1 公里").tag(1000)
                        Text("800 公尺").tag(800)
                        Text("600 公尺").tag(600)
                        Text("500 公尺").tag(500)
                        Text("300 公尺").tag(300)
                    }
                    Picker("第二次提醒", selection: $settings.secondAlert) {
                        Text("不提醒").tag(0)
                        Text("500 公尺").tag(500)
                        Text("300 公尺").tag(300)
                        Text("200 公尺").tag(200)
                    }
                    Toggle("通過照相機時響一聲", isOn: $settings.passSound)
                    Button("試聽：通過") { driver.test(.passed) }.buttonStyle(.bordered)
                } header: {
                    Text("提醒時機")
                } footer: {
                    Text("第二次提醒要比第一次近 100 公尺以上才會響。超速時每一段都用超速警告，150 公尺內還超速會再警告一次。語音模式會唸距離，例如「前方 1 公里測速，速限 100」。")
                }
                Section {
                    Picker("校正方式", selection: $settings.calMode) {
                        Text("不校正").tag(0)
                        Text("加固定時速").tag(1)
                        Text("加百分比").tag(2)
                    }
                    if settings.calMode != 0 {
                        Stepper(value: $settings.calValue, in: -5...15) {
                            Text(settings.calMode == 1 ? "加 \(settings.calValue) km/h" : "加 \(settings.calValue)%")
                        }
                        Toggle("超速判定用校正後的時速", isOn: $settings.judgeCalibrated)
                    }
                    if driver.running {
                        Text("目前 GPS \(Int(driver.rawKmh.rounded())) km/h → 顯示 \(Int(driver.kmh.rounded())) km/h")
                            .foregroundColor(.gray)
                    }
                } header: {
                    Text("時速校正")
                } footer: {
                    Text("車上時速表通常比實際快一點。GPS 比時速表慢 4～5 km/h 時，選「加固定時速」加 5；如果是車速越快差越多，改用「加百分比」。請由乘客對照時速表調整。「超速判定用校正後的時速」開著：依畫面上的時速判斷超速（和時速表一致）；關掉：依 GPS 實際時速（和照相機量到的比較接近）。")
                }
                Section("判斷") {
                    Picker("超速判定", selection: $settings.margin) {
                        Text("超過速限就警告").tag(0)
                        Text("超過速限 5").tag(5)
                        Text("超過速限 10").tag(10)
                    }
                    Toggle("只提醒同方向的照相機", isOn: $settings.dirFilter)
                    Toggle("開始後螢幕保持亮著", isOn: $settings.keepScreenOn)
                    Toggle("省電：附近沒有照相機時降低 GPS 精準度", isOn: $settings.powerSave)
                }
                Section {
                    NavigationLink("我新增的照相機（\(custom.items.count)）") { CustomCamerasView() }
                    NavigationLink("已標為不準的點（\(settings.muted.count)）") { MutedView() }
                    NavigationLink("已修改速限的點（\(settings.limitOverrides.count)）") { OverridesView() }
                } header: {
                    Text("我的修正")
                } footer: {
                    Text("開車時說「嘿 Siri，測速照相機」就會在剛剛經過的地方新增照相機。按錯的「不準」可以在這裡恢復。")
                }
                Section {
                    if driver.reports.isEmpty {
                        Text("還沒有語音回報").foregroundColor(.gray)
                    }
                    ForEach(driver.reports) { rp in
                        HStack {
                            Text("\(dayFmt.string(from: rp.time)) \(rp.kind.label)：\(rp.camera?.address ?? rp.note ?? "目前位置")")
                                .font(.footnote)
                            Spacer()
                            if rp.kind == .wrong, let cam = rp.camera {
                                CameraMenu(camera: cam)
                            }
                        }
                    }
                    if !driver.reports.isEmpty {
                        Button("清除回報清單") { driver.clearReports() }
                    }
                } header: {
                    Text("語音回報")
                } footer: {
                    Text("開車時說「嘿 Siri，測速提醒誤叫」記下誤叫；「嘿 Siri，測速照相機」新增沒提醒的照相機；「嘿 Siri，測速提醒記錄」記一句話。誤叫只記錄不會馬上靜音，停車後在這裡按「修改」→「標為不準」。")
                }
                Section {
                    Button("匯出行車紀錄（最近 14 天）") {
                        if let u = TripLog.exportFile(extra: driver.snapshot()) { export = ExportFile(url: u) } else { noLog = true }
                    }
                    if noLog { Text("還沒有行車紀錄").foregroundColor(.gray) }
                } header: {
                    Text("行車紀錄")
                } footer: {
                    Text(TripLog.summary() + "。匯出後用 LINE 或「儲存到檔案」傳給開發者分析。")
                }
                Section {
                    if driver.history.isEmpty {
                        Text("還沒有提醒").foregroundColor(.gray)
                    }
                    ForEach(driver.history) { h in
                        HStack {
                            Text("\(dayFmt.string(from: h.time)) \(h.camera.address)（\(limitText(settings.limitOverrides[h.camera.id] ?? driver.originalLimit(h.camera.id) ?? h.camera.limit))）")
                                .font(.footnote)
                            Spacer()
                            CameraMenu(camera: h.camera)
                        }
                    }
                } header: {
                    Text("最近提醒過的點")
                } footer: {
                    Text("停車後再看：按「修改」可以標為不準（不再提醒）、取消不準，或改這支的速限。")
                }
                Group {
                Section("測速資料") {
                    Text("共 \(store.cameras.count) 處")
                    Text("官方資料變動：\(store.changed.isEmpty ? "—" : store.changed)")
                    Text("最近檢查：\(store.checked.isEmpty ? "—" : store.checked)")
                    if let e = store.lastError { Text(e).foregroundColor(warnColor) }
                    Button(store.updating ? "更新中…" : "立即更新") { store.refresh() }.disabled(store.updating)
                }
                Section("版本") {
                    Text(versionText).foregroundColor(.gray)
                }
                }
            }
            .navigationTitle("設定")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .sheet(item: $export) { f in ShareSheet(url: f.url) }
        }
        .preferredColorScheme(.dark)
    }

    private var versionText: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?")（\(i?["CFBundleVersion"] as? String ?? "?")）"
    }
}


struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// iPhone 的分享面板（LINE、儲存到檔案、AirDrop…）
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
