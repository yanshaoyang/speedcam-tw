import CoreLocation
import Foundation
import MapKit
import SwiftUI

// 1.3：使用者自己新增的照相機（開車時說「嘿 Siri，測速照相機」）、不準／速限修正的清單與編輯畫面

struct CustomCamera: Codable, Identifiable, Equatable {
    var id = UUID()
    var lat: Double
    var lon: Double
    var heading: Double?     // nil = 雙向都提醒
    var limit: Int           // 0 = 速限不明（只提醒、不判斷超速）
    var created: Date
    var road: String
    var trail: [[Double]]    // 新增當下最近的路線 [緯度, 經度]，地圖上顯示用

    var placeText: String { road.isEmpty ? String(format: "%.5f, %.5f", lat, lon) : road }
    var directionText: String { heading.map { Geo.directionName($0) } ?? "雙向" }

    var camera: Camera {
        Camera(lat: lat, lon: lon, limit: limit, heading: heading, axis: nil,
               address: "我新增：" + placeText, rawDirection: directionText)
    }
}

/// 存在手機裡（Application Support/custom.json）
final class CustomStore: ObservableObject {
    @Published private(set) var items: [CustomCamera] = []

    private var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("custom.json")
    }

    init() {
        if let d = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([CustomCamera].self, from: d) { items = list }
    }

    func add(_ c: CustomCamera) { items.insert(c, at: 0); save() }

    func update(_ c: CustomCamera) {
        guard let i = items.firstIndex(where: { $0.id == c.id }) else { return }
        items[i] = c
        save()
    }

    func remove(_ id: UUID) { items.removeAll { $0.id == id }; save() }

    func remove(at offsets: IndexSet) {
        for i in offsets.sorted(by: >) where i < items.count { items.remove(at: i) }
        save()
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(items) { try? d.write(to: url, options: .atomic) }
    }

    /// 用位置查路名（例：臺北市大安區 信義路三段）
    static func lookupRoad(lat: Double, lon: Double, done: @escaping (String) -> Void) {
        CLGeocoder().reverseGeocodeLocation(CLLocation(latitude: lat, longitude: lon), preferredLocale: Locale(identifier: "zh_TW")) { marks, _ in
            guard let p = marks?.first else { return }
            let area = (p.locality ?? p.administrativeArea ?? "") + (p.subLocality ?? "")
            let road = p.thoroughfare ?? p.name ?? ""
            let text = [area, road].filter { !$0.isEmpty }.joined(separator: " ")
            if !text.isEmpty { DispatchQueue.main.async { done(text) } }
        }
    }
}

let limitOptions = [0, 30, 40, 50, 60, 70, 80, 90, 100, 110]
func limitText(_ v: Int) -> String { v > 0 ? "速限 \(v)" : "速限不明" }

// MARK: - 清單

/// 我新增的照相機
struct CustomCamerasView: View {
    @EnvironmentObject var custom: CustomStore
    private let fmt: DateFormatter = { let f = DateFormatter(); f.dateFormat = "M/d HH:mm"; return f }()

    var body: some View {
        List {
            Section {
                if custom.items.isEmpty {
                    Text("還沒有新增").foregroundColor(.gray)
                }
                ForEach(custom.items) { c in
                    NavigationLink {
                        CustomCameraDetail(item: c)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.placeText)
                            Text("\(fmt.string(from: c.created))・\(c.directionText)・\(limitText(c.limit))")
                                .font(.footnote).foregroundColor(.gray)
                        }
                    }
                }
                .onDelete { custom.remove(at: $0) }
            } footer: {
                Text("開車時遇到沒提醒的照相機，說「嘿 Siri，測速照相機」就會新增，下次經過會提醒。往左滑可以刪除；點進去可以看地圖、調整位置、改速限。")
            }
        }
        .navigationTitle("我新增的照相機")
    }
}

/// 單一新增點：地圖調整位置、改速限、方向、刪除
struct CustomCameraDetail: View {
    @EnvironmentObject var custom: CustomStore
    @Environment(\.dismiss) private var dismiss
    @State var item: CustomCamera
    @State private var center = CLLocationCoordinate2D(latitude: 0, longitude: 0)
    @State private var satellite = true
    @State private var askDelete = false

    var body: some View {
        Form {
            Section {
                ZStack {
                    PinMap(pin: CLLocationCoordinate2D(latitude: item.lat, longitude: item.lon),
                           trail: item.trail.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil },
                           satellite: satellite, center: $center)
                    Image(systemName: "plus").font(.title.bold()).foregroundColor(.yellow).allowsHitTesting(false)
                }
                .frame(height: 300)
                .listRowInsets(EdgeInsets())
                Toggle("衛星圖", isOn: $satellite)
                Button("把照相機移到十字的位置") {
                    item.lat = center.latitude
                    item.lon = center.longitude
                    custom.update(item)
                    CustomStore.lookupRoad(lat: item.lat, lon: item.lon) { road in
                        item.road = road
                        custom.update(item)
                    }
                }
            } footer: {
                Text("紅點是目前位置，藍線是新增當下的路線。拖動地圖讓黃色十字對準照相機，再按上面的按鈕。")
            }
            Section("設定") {
                Picker("速限", selection: $item.limit) {
                    ForEach(limitOptions, id: \.self) { Text(limitText($0)).tag($0) }
                }
                .onChange(of: item.limit) { _ in custom.update(item) }
                Toggle("雙向都提醒", isOn: Binding(
                    get: { item.heading == nil },
                    set: { both in
                        item.heading = both ? nil : (item.trail.count >= 2 ? trailHeading() : 0)
                        custom.update(item)
                    }))
                Text("方向：\(item.directionText)").foregroundColor(.gray)
                Text("位置：\(item.placeText)").foregroundColor(.gray)
            }
            Section {
                Button("刪除這個照相機", role: .destructive) { askDelete = true }
            }
        }
        .navigationTitle("我新增的照相機")
        .confirmationDialog("確定刪除？", isPresented: $askDelete, titleVisibility: .visible) {
            Button("刪除", role: .destructive) {
                custom.remove(item.id)
                dismiss()
            }
        }
    }

    private func trailHeading() -> Double {
        let a = item.trail[max(0, item.trail.count - 3)], b = item.trail[item.trail.count - 1]
        return Geo.bearing(a[0], a[1], b[0], b[1])
    }
}

/// 已標為不準的點：可以一筆一筆恢復
struct MutedView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var driver: Driver

    var body: some View {
        List {
            Section {
                if settings.muted.isEmpty { Text("沒有標為不準的點").foregroundColor(.gray) }
                ForEach(settings.muted.sorted(), id: \.self) { id in
                    HStack {
                        Text(driver.cameraName(id)).font(.footnote)
                        Spacer()
                        Button("恢復提醒") { settings.muted.remove(id) }.buttonStyle(.bordered)
                    }
                }
                if settings.muted.count > 1 {
                    Button("全部恢復") { settings.muted = [] }
                }
            } footer: {
                Text("按「恢復提醒」後，這個照相機會再提醒。")
            }
        }
        .navigationTitle("已標為不準的點")
    }
}

/// 已修改速限的點：可以恢復成官方速限
struct OverridesView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var driver: Driver

    var body: some View {
        List {
            Section {
                if settings.limitOverrides.isEmpty { Text("沒有修改過速限").foregroundColor(.gray) }
                ForEach(settings.limitOverrides.keys.sorted(), id: \.self) { id in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(driver.cameraName(id)).font(.footnote)
                            Text("改成 \(limitText(settings.limitOverrides[id] ?? 0))（原本 \(limitText(driver.originalLimit(id) ?? 0))）")
                                .font(.footnote).foregroundColor(.gray)
                        }
                        Spacer()
                        Button("恢復") { settings.limitOverrides[id] = nil }.buttonStyle(.bordered)
                    }
                }
            } footer: {
                Text("在「最近提醒過的點」按「修改」可以改單一照相機的速限。")
            }
        }
        .navigationTitle("已修改速限的點")
    }
}

/// 提醒過的點旁邊的選單：標為不準／取消、修改速限
struct CameraMenu: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var driver: Driver
    let camera: Camera

    var body: some View {
        let muted = settings.muted.contains(camera.id)
        Menu {
            Button(muted ? "取消不準（恢復提醒）" : "標為不準（不再提醒）") { driver.toggleMute(camera) }
            Picker("修改速限", selection: Binding(
                get: { settings.limitOverrides[camera.id] ?? driver.originalLimit(camera.id) ?? camera.limit },
                set: { v in
                    let orig = driver.originalLimit(camera.id) ?? camera.limit
                    settings.limitOverrides[camera.id] = v == orig ? nil : v
                })) {
                ForEach(limitOptions, id: \.self) { Text(limitText($0)).tag($0) }
            }
            .pickerStyle(.menu)
        } label: {
            Text(muted ? "已標不準" : "修改").font(.footnote)
        }
    }
}

// MARK: - 地圖

/// 可拖動的地圖：顯示照相機位置與路線，回報地圖中心座標
struct PinMap: UIViewRepresentable {
    let pin: CLLocationCoordinate2D
    let trail: [CLLocationCoordinate2D]
    let satellite: Bool
    @Binding var center: CLLocationCoordinate2D

    func makeUIView(context: Context) -> MKMapView {
        let m = MKMapView()
        m.delegate = context.coordinator
        m.setRegion(MKCoordinateRegion(center: pin, latitudinalMeters: 500, longitudinalMeters: 500), animated: false)
        if trail.count >= 2 { m.addOverlay(MKPolyline(coordinates: trail, count: trail.count)) }
        let a = MKPointAnnotation()
        a.coordinate = pin
        m.addAnnotation(a)
        return m
    }

    func updateUIView(_ m: MKMapView, context: Context) {
        m.mapType = satellite ? .hybrid : .standard
        if let a = m.annotations.compactMap({ $0 as? MKPointAnnotation }).first,
           a.coordinate.latitude != pin.latitude || a.coordinate.longitude != pin.longitude {
            a.coordinate = pin
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, MKMapViewDelegate {
        let parent: PinMap
        init(_ p: PinMap) { parent = p }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            let c = mapView.centerCoordinate
            DispatchQueue.main.async { self.parent.center = c }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            let r = MKPolylineRenderer(overlay: overlay)
            r.strokeColor = .systemBlue
            r.lineWidth = 4
            return r
        }
    }
}
