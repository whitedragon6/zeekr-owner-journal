import SwiftUI
import UIKit
import MapKit

@MainActor struct LocationPanel: View {
    @ObservedObject var store: DriveStore
    @Environment(\.dismiss) private var dismiss
    @State private var point: VehiclePoint?
    @State private var bindingRevision: Int?
    @State private var message: String?
    @State private var revealed = false
    @State private var stations = false
    @State private var address: String?
    @State private var request = UUID()
    @State private var covered = true
    @State private var mapIssue: String?

    private var active: Bool { !covered && UIApplication.shared.applicationState == .active }

    var body: some View {
        let readID = active && store.automaticChecks && !stations ? request : nil
        GeometryReader { geo in
            ScrollView {
                if !active {
                    notice("位置已隐藏", icon: "lock.fill")
                } else if let point, store.automaticChecks, bindingRevision == store.revision {
                    TimelineView(.periodic(from: .now, by: 15)) { tick in
                        let old = tick.date.timeIntervalSince(point.at) > 900
                        let wide = geo.size.width >= 610
                        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 14))
                                          : AnyLayout(VStackLayout(spacing: 12))
                        layout {
                            vehicleMap(point)
                                .frame(height: wide ? max(324, geo.size.height - 24) : max(170, min(320, geo.size.height * 0.4)))
                                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                            summary(point, old: old)
                                .frame(width: wide ? min(340, geo.size.width * 0.43) : nil)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                } else if let message {
                    notice(message, icon: "location.slash")
                } else {
                    ProgressView("正在读取最后位置").padding(.vertical, 54)
                }
            }
            .scrollIndicators(.hidden)
        }
        .background(LinearGradient(colors: [.blue.opacity(0.12), .clear], startPoint: .topLeading, endPoint: .center)
            .background(Color(uiColor: .systemGroupedBackground)).ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Text("车辆位置").font(.title2.bold())
                Spacer()
                Button { covered = true; clear(); dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold))
                        .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                }.foregroundStyle(.primary).accessibilityLabel("关闭").accessibilityIdentifier("position.close")
            }.padding(.horizontal, 20).padding(.vertical, 8).background(.ultraThinMaterial)
        }
        .fullScreenCover(isPresented: $stations) { StationPanel(store: store) }
        .task(id: readID) {
            guard active, !stations, !Task.isCancelled, point == nil else { return }
            guard store.automaticChecks else { message = VehicleLinkError.unpaired.positionMessage; return }
            guard let id = readID, id == request else { return }
            let initial = store.revision
            do {
                let result = try await store.position()
                guard !Task.isCancelled, request == id, active, store.automaticChecks, initial == store.revision else { return }
                guard result.at <= result.checked, result.checked <= Date() else { throw VehicleLinkError.invalid }
                bindingRevision = initial
                point = result
                let description = await Self.addressText(result.mapCoordinate)
                guard !Task.isCancelled, request == id, active, store.automaticChecks, initial == store.revision else { return }
                address = description ?? "街道地址暂不可用，请查看地图标记"
            } catch {
                guard !Task.isCancelled, request == id, active else { return }
                message = (error as? VehicleLinkError ?? .offline).positionMessage
            }
        }
        .onAppear { covered = UIApplication.shared.applicationState != .active }
        .onChange(of: store.revision) { _, _ in covered = true; clear(); dismiss() }
        .onChange(of: store.automaticChecks) { _, paired in
            clear()
            if !paired { message = VehicleLinkError.unpaired.positionMessage }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in
            covered = true; clear()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in covered = false }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            covered = true; clear()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in covered = false }
        .onDisappear { covered = true; clear() }
    }

    private func vehicleMap(_ point: VehiclePoint) -> some View {
        let target = point.mapCoordinate
        let region = MKCoordinateRegion(center: target, latitudinalMeters: 460, longitudinalMeters: 460)
        return Map(initialPosition: .region(region), interactionModes: [.pan, .zoom]) {
            Marker("车辆", systemImage: "car.fill", coordinate: target).tint(.blue)
        }
        .mapStyle(.standard(elevation: .flat))
        .mapControls { MapScaleView() }
        .id(request).privacySensitive().accessibilityIdentifier("position.map")
    }

    private static func addressText(_ coordinate: CLLocationCoordinate2D) async -> String? {
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        if let text = await streetAddress(location), !text.isEmpty { return text }
        guard !Task.isCancelled else { return nil }
        let nearby = MKLocalPointsOfInterestRequest(center: coordinate, radius: 300)
        guard let response = try? await MKLocalSearch(request: nearby).start() else { return nil }
        var best: (String, CLLocationDistance)?
        for place in response.mapItems {
            guard let name = place.name, !name.isEmpty else { continue }
            let candidate: CLLocation?
            if #available(iOS 26.0, *) { candidate = place.location }
            else { candidate = place.placemark.location }
            guard let distance = candidate?.distance(from: location),
                  distance <= 300, distance < (best?.1 ?? .infinity) else { continue }
            best = (name, distance)
        }
        guard let (name, meters) = best else { return nil }
        return meters < 20 ? name + "附近" : "距" + name + "约" + String(Int(round(meters / 10)) * 10) + "米"
    }

    private static func streetAddress(_ location: CLLocation) async -> String? {
        let locale = Locale(identifier: "zh_CN")
        if #available(iOS 26.0, *) {
            guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
            request.preferredLocale = locale
            guard let item = try? await request.mapItems.first else { return nil }
            let value = [item.address?.fullAddress, item.address?.shortAddress, item.name]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            return value?.replacingOccurrences(of: "\n", with: " ")
        } else {
            guard let place = try? await CLGeocoder().reverseGeocodeLocation(location, preferredLocale: locale).first else { return nil }
            let street = [place.thoroughfare, place.subThoroughfare].compactMap { $0 }.joined()
            let text = [place.locality, place.subLocality, street.isEmpty ? place.name : street].compactMap { $0 }.joined()
            return text.isEmpty ? nil : text
        }
    }

    private func summary(_ value: VehiclePoint, old: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(old ? "上报已过期" : "最后上报位置", systemImage: old ? "clock.badge.exclamationmark" : "mappin.and.ellipse")
                .font(.subheadline.weight(.semibold)).foregroundStyle(old ? Color.orange : Color.accentColor)
            Text(address ?? "正在查询附近地址…")
                .font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("position.address").privacySensitive()
            Text("车况上报  " + value.at.formatted(.dateTime.month().day().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "zh_CN"))))
                .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
            if let car = store.journey.points.last, car.at > value.at {
                Text("这处位置早于最新车况。").font(.footnote).foregroundStyle(.orange)
            }
            Button(action: openMarker) {
                Label("高德寻车", systemImage: "arrow.up.right.square.fill")
                    .frame(maxWidth: .infinity, minHeight: 33)
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .disabled(store.roadSignal).accessibilityIdentifier("position.amap")
                .accessibilityHint("在高德地图 App 标出这个位置")
            Button { revealed=false; stations=true } label: {
                Label("附近充电站",systemImage:"ev.charger.fill").frame(maxWidth:.infinity,minHeight:32)
            }.buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityIdentifier("position.stations")
            if store.roadSignal {
                Text("检测到行驶信号，请停妥后再寻车。").foregroundStyle(.orange).font(.footnote)
            } else if let mapIssue {
                Text(mapIssue).font(.footnote).foregroundStyle(.secondary)
            }
            HStack {
                Button { revealed.toggle() } label: {
                    Label(revealed ? "隐藏坐标" : "显示坐标", systemImage: revealed ? "eye.slash" : "eye")
                        .frame(minHeight: 44)
                }.accessibilityIdentifier("position.reveal")
                Spacer(minLength: 8)
                retry.fixedSize(horizontal: true, vertical: false)
            }.font(.subheadline).lineLimit(1).minimumScaleFactor(0.8)
            if revealed && active && store.automaticChecks {
                VStack(alignment: .leading, spacing: 5) {
                    Text(value.mars ? "高德坐标 · GCJ-02" : "原始坐标 · WGS 84").font(.caption).foregroundStyle(.secondary)
                    Text(value.coordinateText).font(.footnote.monospacedDigit())
                    Text("采集于 " + value.checked.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                }.privacySensitive()
            }
            Text("地址由系统地图按最后一个位置估算。无独立 GPS 时间，可能与当前停车点有偏差。")
                .font(.footnote).foregroundStyle(.secondary)
        }.locationCard()
    }

    private var retry: some View {
        Button { clear() } label: {
            Label("重新读取", systemImage: "arrow.clockwise").frame(maxWidth: .infinity, minHeight: 44)
        }.accessibilityIdentifier("position.retry")
    }

    private func notice(_ text: String, icon: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            Text(text).font(.headline)
            if active && store.automaticChecks { retry }
        }.locationCard().padding(16)
    }

    private func clear() {
        request = UUID()
        point = nil; bindingRevision = nil; message = nil; revealed = false; address = nil; mapIssue = nil
    }

    private func openMarker() {
        guard active, store.automaticChecks, bindingRevision == store.revision, !store.roadSignal, let point else { return }
        revealed = false
        guard let url = point.mapURL, url.scheme == "iosamap", url.host == "viewMap",
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil else {
            mapIssue = "地图链接未通过校验。"; return
        }
        guard let app = URL(string: "iosamap://"), UIApplication.shared.canOpenURL(app) else {
            mapIssue = "未检测到高德地图 App，请安装后重试。"; return
        }
        #if targetEnvironment(simulator)
        mapIssue = "模拟器不打开外部地图。"
        #else
        let id = request
        UIApplication.shared.open(url, options: [:]) { ok in
            if !ok && request == id { mapIssue = "无法打开高德地图 App，请稍后重试。" }
        }
        #endif
    }
}

private extension View {
    func locationCard() -> some View {
        padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(.white.opacity(0.22), lineWidth: 0.8) }
    }
}

extension VehiclePoint {
    // 仅供 MapKit 展示。近似反算 GCJ-02 → WGS-84，高德仍使用原始坐标。
    var mapCoordinate: CLLocationCoordinate2D {
        var point = CLLocationCoordinate2D(latitude: lat, longitude: lon)
        guard mars else { return point }
        let radians = Double.pi / 180, e2 = 0.006693421622965943
        for _ in 0..<2 {
            let x = point.longitude - 105, y = point.latitude - 35
            let u = x * Double.pi, v = y * Double.pi
            let common = 20 * (sin(6*u) + sin(2*u))
            var dy = -100 + 2*x + 3*y + 0.2*y*y + 0.1*x*y + 0.2*sqrt(abs(x))
            var dx = 300 + x + 2*y + 0.1*x*x + 0.1*x*y + 0.1*sqrt(abs(x))
            dy += (common + 20*sin(v) + 40*sin(v/3) + 160*sin(v/12) + 320*sin(v/30)) * 2/3
            dx += (common + 20*sin(u) + 40*sin(u/3) + 150*sin(u/12) + 300*sin(u/30)) * 2/3
            let phi = point.latitude * radians
            let m = 1 - e2 * sin(phi) * sin(phi)
            let scale = sqrt(m) / (6378245 * radians)
            point.latitude = lat - dy * scale * m / (1 - e2)
            point.longitude = lon - dx * scale / cos(phi)
        }
        return point
    }
}
