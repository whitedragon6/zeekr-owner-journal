import SwiftUI
import MapKit

@MainActor struct StationPanel: View {
    @ObservedObject var store: DriveStore
    var compare: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("trip.reserve") private var reserve = 15.0

    private struct RouteWork: Equatable { let id: UUID; let station: NearbyStation }
    @State private var active = false
    @State private var request = UUID()
    @State private var origin: VehiclePoint?
    @State private var radius = 3
    @State private var filter: StationFilter = .all
    @State private var byTime = true
    @State private var plan = StationPlan()
    @State private var returning: StationReturn?
    @State private var cached = [StationFilter: (at: Date, results: StationResults)]()
    @State private var partial = false
    @State private var focusRoute = false
    @State private var zoomedIn = false
    @State private var mapScale = 0.0
    @State private var notice: String?
    @State private var mapItem: MKMapItem?
    @State private var charging = false
    @State private var chargeHistory: ChargeHistory?
    @State private var issue: String?
    @State private var camera: MapCameraPosition = .automatic
    @State private var selection = 0
    private let green = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ?
        UIColor(red: 0.39, green: 0.91, blue: 0.77, alpha: 1) : UIColor(red: 0, green: 0.43, blue: 0.34, alpha: 1) })
    private let surface = Color(uiColor: .secondarySystemGroupedBackground)
    private var meters: Double { Double(radius) * 1000 }
    private var authorized: Bool { store.automaticChecks }

    var body: some View {
        let readID = active && authorized ? request : nil
        let next = plan.next.map { RouteWork(id: request, station: $0) }
        GeometryReader { frame in
            let wide = frame.size.width >= 600 && !typeSize.isAccessibilitySize && origin != nil
            let split = wide && frame.size.height >= 550 && typeSize <= .xLarge
            let desk: CGFloat? = {
                if wide, active, case .desk(let middle) = DuoLayout.inView(frame) { return middle }
                return nil
            }()
            VStack(spacing: 10) {
                if let desk {
                    VStack(spacing: 8) { heading; panelMap }.frame(height: desk - 17)
                } else { heading }
                if active {
                    controls
                    TimelineView(.periodic(from: .now, by: 30)) { tick in
                        let model = energy(at: tick.date)
                        if desk != nil {
                            HStack(alignment: .top, spacing: 14) {
                                if let station = plan.selected {
                                    ScrollView {
                                        detail(station, model)
                                        compareButton
                                    }.scrollIndicators(.hidden).frame(width: (frame.size.width - 50) * 0.50)
                                }
                                results(mapHeight: nil, showDetail: false, showCompare: plan.selected == nil, model: model)
                            }
                        } else if wide {
                            HStack(alignment: .top, spacing: 14) {
                                VStack(spacing: 12) {
                                    panelMap
                                    if split, let selected = plan.selected {
                                        detail(selected, model).fixedSize(horizontal: false, vertical: true)
                                    }
                                }.frame(width: (frame.size.width - 50) * 0.50)
                                results(mapHeight: nil, showDetail: !split, model: model)
                            }
                        } else {
                            let height = frame.size.height * (typeSize.isAccessibilitySize ? 0.22 : 0.29)
                            results(mapHeight: min(300, max(135, height)), showDetail: true, model: model)
                        }
                    }
                } else { Spacer() }
            }
            .padding(.horizontal, wide ? 18 : 14)
            .padding(.top, 8)
            .padding(.bottom, wide ? 12 : 0)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .task(id: readID) {
            guard active, authorized, !Task.isCancelled, let readID, readID == request else { return }
            await search(id: readID)
        }
        .task(id: next) {
            if let next { await directions(next.station, id: next.id) }
        }
        .onAppear { active = UIApplication.shared.applicationState == .active }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.willDeactivateNotification)) { _ in suspend(remember: true) }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { _ in active = true }
        .stationPlace($mapItem)
        .sheet(isPresented: $charging, onDismiss: { chargeHistory = nil }) {
            TimelineView(.periodic(from: .now, by: 30)) { tick in
                if active, authorized, !store.roadSignal {
                    if let history = chargeHistory {
                        ChargePlanner(plan: plan, energy: energy(at: tick.date), history: history,
                                      pick: pick, check: { openMap($0, lookup: true) })
                    } else {
                        ProgressView("整理充电记录…").task { await prepareHistory() }
                    }
                }
            }.stationAlert($issue)
        }
        .onChange(of: store.roadSignal) { _, moving in
            if moving { mapItem = nil; charging = false; chargeHistory = nil }
        }
        .onChange(of: authorized) { _, _ in reset() }
        .onChange(of: store.latest?.at) { _, stamp in
            if active, authorized, let stamp, let origin, stamp > origin.at { reset() }
        }
        .onChange(of: store.revision) { _,_ in suspend(); dismiss() }
        .onDisappear { suspend() }
        .stationAlert(Binding(get: { charging ? nil : issue }, set: { issue = $0 }))
    }

    private var heading: some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text("附近充电站").font(.title2.bold()).accessibilityIdentifier("stations.title")
                if let origin {
                    TimelineView(.periodic(from: .now, by: 30)) { tick in
                        let old = tick.date.timeIntervalSince(origin.at) > 900
                        let clock = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
                        let format = Calendar.current.isDate(origin.at, inSameDayAs: tick.date) ? clock : clock.month().day()
                        let time = origin.at.formatted(format.locale(Locale(identifier: "zh_CN")))
                        let suffix = old ? " 仅供参考" : typeSize.isAccessibilitySize ? "" : " 上报"
                        Text(( "车位 · ") + time + suffix)
                            .foregroundStyle(old ? Color.orange : Color.secondary)
                            .lineLimit(2)
                    }.font(.caption)
                } else { Text("以车辆最后位置为中心").font(.caption).foregroundStyle(.secondary) }
            }.lineLimit(1).minimumScaleFactor(0.74)
            Spacer(minLength: 0)
            Menu {
                Picker("查找范围",selection:$radius) {
                    ForEach([1,3,5,10],id: \.self) { km in Text("\(km) km").tag(km) }
                }
            } label: {
                HStack(spacing:4) {
                    Text("\(radius) km").font(.subheadline.weight(.semibold))
                    Image(systemName:"chevron.down").font(.caption.bold())
                }.padding(.horizontal,10).frame(minHeight:44).duoCapsule()
            }.accessibilityIdentifier("stations.distance")
                .onChange(of:radius) { _,_ in reset(keepOrigin:true) }
            Button { reset() } label: { Image(systemName:"arrow.clockwise").frame(width: 44, height: 44) }
                .accessibilityLabel("重新查找").accessibilityIdentifier("stations.retry")
            Button { dismiss() } label: { Image(systemName:"xmark").frame(width: 44, height: 44) }
                .duoCapsule()
                .accessibilityLabel("关闭充电站").accessibilityIdentifier("stations.close")
        }.buttonStyle(.plain).font(.body.weight(.medium))
    }

    private var controls: some View {
        Picker("运营商", selection: $filter) {
            ForEach(StationFilter.allCases) { choice in Text(choice.rawValue).tag(choice) }
        }.pickerStyle(.segmented).accessibilityIdentifier("stations.brand")
            .onChange(of: filter) { _,_ in reset(keepOrigin:true, keepSearch:true) }
    }

    private var searchButton: some View {
        Group {
            if filter == .usual {
                Menu {
                    ForEach(StationFilter.allCases.filter { $0 != .usual }) { choice in
                        Button(choice == .all ? "全部充电站" : choice.rawValue) { openMap(nil, search: choice) }
                    }
                } label: {
                    HStack(spacing: 5) { Text("高德搜站"); Image(systemName: "chevron.down").font(.caption.bold()) }
                }
            } else {
                Button { openMap(nil) } label: { Label("高德搜站",systemImage:"arrow.up.right") }
            }
        }.font(.subheadline.weight(.semibold)).frame(minHeight:42)
            .accessibilityIdentifier("stations.amap").disabled(store.roadSignal)
    }

    // Anchor the label away from the car without changing the station point or the route endpoint.
    private func pinAnchor(_ station: NearbyStation, car: CLLocationCoordinate2D) -> UnitPoint {
        let a = MKMapPoint(car), b = MKMapPoint(station.coordinate)
        let dx = b.x - a.x, dy = b.y - a.y
        guard mapScale > 0, hypot(dx, dy) < 35 * mapScale else { return .center }
        if abs(dx) > abs(dy) { return dx > 0 ? .leading : .trailing }
        return dy > 0 ? .top : .bottom
    }

    @ViewBuilder private var panelMap: some View {
        if let origin {
            GeometryReader { frame in
                Map(position: $camera, interactionModes: [.pan, .zoom]) {
                    if let route = plan.current { MapPolyline(route.polyline).stroke(.blue, lineWidth: 5) }
                    Annotation("", coordinate: origin.mapCoordinate) {
                        Image(systemName: "car.fill").font(.subheadline).foregroundStyle(.white)
                            .frame(width: 34, height: 34).background(.blue, in: Circle())
                            .overlay(Circle().stroke(.white, lineWidth: 2)).shadow(radius: 3).accessibilityLabel("车辆最后位置")
                    }
                    ForEach(plan.pins(scale: mapScale, zoomed: zoomedIn), id: \.station.id) { item in
                        let index = item.index
                        let station = item.station
                        Annotation("", coordinate: station.coordinate, anchor: pinAnchor(station, car: origin.mapCoordinate)) {
                            Button { pick(station) } label: {
                                let number = item.numbered
                                ZStack {
                                    if number { pin(index, chosen: plan.selected == station) }
                                    else {
                                        Circle().fill(green).frame(width: 12, height: 12)
                                            .overlay(Circle().stroke(.white, lineWidth: 2)).shadow(radius: 1)
                                    }
                                }.frame(width: number ? 44 : 28, height: number ? 44 : 28).contentShape(Circle())
                            }.buttonStyle(.plain).accessibilityLabel(station.name)
                                .accessibilityIdentifier("stations.pin.\(index)")
                        }
                    }
                }
                .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
                .onMapCameraChange(frequency: .onEnd) { context in
                    mapScale = context.rect.width / max(1, frame.size.width)
                    zoomedIn = context.rect.width < 900 * MKMapPointsPerMeterAtLatitude(origin.mapCoordinate.latitude)
                }
                .overlay(alignment: .topTrailing) {
                    Button { fit() } label: { Image(systemName: "scope").frame(width: 44, height: 44) }
                        .duoCapsule().padding(10).accessibilityLabel("显示全部站点").accessibilityIdentifier("stations.allPins")
                }
                .clipShape(RoundedRectangle(cornerRadius: 23,style: .continuous)).privacySensitive()
            }
        }
    }

    private func pin(_ index: Int, chosen: Bool) -> some View {
        Text(String(index+1)).font(.system(.subheadline, design:.rounded).bold()).monospacedDigit()
            .foregroundStyle(chosen ? Color.white : green)
            .frame(width: chosen ? 33 : 27, height: chosen ? 33 : 27)
            .background(chosen ? Color(red: 0, green: 0.44, blue: 0.34) : surface, in: Circle())
            .overlay(Circle().stroke(chosen ? Color.white : green.opacity(0.6),lineWidth: 1.5))
            .shadow(color:.black.opacity(0.17),radius:3,y:2)
    }

    @ViewBuilder private var compareButton: some View {
        if let compare {
            Button { compare(); dismiss() } label: {
                Label("常用站费用与用时对比", systemImage: "equal.circle").frame(minHeight: 44)
            }.accessibilityIdentifier("stations.compare")
        }
    }

    private func results(mapHeight: CGFloat?, showDetail: Bool, showCompare: Bool = true, model: StationEnergy?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Color.clear.frame(height: 0).id("station.top").padding(.bottom, -12)
                    if let mapHeight, origin != nil { panelMap.frame(height: mapHeight) }
                    if let station = plan.selected {
                        if showDetail { detail(station, model) }
                        list(model)
                    } else {
                        empty
                        searchButton.frame(maxWidth: .infinity)
                    }
                    if showCompare { compareButton }
                    Text("按站名匹配极氪、星星充电和特来电。充电类型、楼层来自地图文字。自营权益、价格和空闲枪位请向运营商核实。\n路线从车辆上报位置估算。高德从手机位置规划，路线可能不同。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.bottom, 24).frame(maxWidth: .infinity, alignment: .leading)
            }.scrollIndicators(.hidden)
            .onChange(of: selection) { _,_ in
                if showDetail {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { proxy.scrollTo("station.top", anchor: .top) }
                }
            }
            .onChange(of: request) { _,_ in proxy.scrollTo("station.top", anchor: .top) }
        }
    }

    @ViewBuilder private var empty: some View {
        let unavailable = (store.phoneLinked ? VehicleLinkError.expired : .unpaired).positionMessage
        if let notice = authorized ? notice : unavailable {
            VStack(spacing: 12) {
                Image(systemName:"ev.charger").font(.largeTitle).foregroundStyle(green)
                Text(notice).font(.subheadline).multilineTextAlignment(.center)
                if origin == nil {
                    if authorized {
                        Button("重新读取位置") { reset() }
                            .buttonStyle(.bordered).accessibilityIdentifier("stations.readAgain")
                    }
                    Text("也可用高德从手机附近搜站").font(.footnote).foregroundStyle(.secondary)
                } else {
                    if filter != .all {
                        Button("查看全部运营商") { filter = .all }.buttonStyle(.bordered)
                    }
                    if radius < 10 {
                        let next = radius == 1 ? 3 : radius == 3 ? 5 : 10
                        Button("扩大到 \(next) km") { radius = next }
                            .buttonStyle(.bordered).accessibilityIdentifier("stations.widen")
                    }
                }
            }.frame(maxWidth: .infinity).padding(.vertical, 18)
        } else {
            ProgressView(origin == nil ? "读取车辆最后位置…" : "正在附近找站…")
                .frame(maxWidth: .infinity).padding(.vertical, 18)
        }
    }

    private func list(_ model: StationEnergy?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Menu {
                    Picker("排序方式", selection: $byTime) {
                        Text("驾车用时优先").tag(true)
                        Text("直线距离优先").tag(false)
                    }
                } label: {
                    Label(byTime ? "驾车用时" : "直线距离", systemImage: "arrow.up.arrow.down")
                        .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                }.accessibilityIdentifier("stations.sort")
                Spacer(minLength: 4)
                searchButton
            }
            HStack(spacing: 6) {
                if plan.next != nil { ProgressView().controlSize(.small) }
                Text("共 \(plan.stations.count) 站 · 已算 \(plan.count) 条路线")
                    .accessibilityIdentifier("stations.count")
                Spacer(minLength: 0)
                if partial { Text("部分查询未完成").foregroundStyle(.orange) }
            }.font(.footnote).foregroundStyle(.secondary)
            if plan.limited {
                Text("路线服务繁忙，请稍后刷新。").font(.footnote).foregroundStyle(.secondary)
            }
            if let model, let choice = plan.alternative(model) {
                Button { pick(choice.station) } label: {
                    HStack {
                        Image(systemName: "arrow.triangle.swap")
                        Text(choice.station.brand?.rawValue ?? choice.station.name).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(choice.label).fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.right").font(.caption.bold())
                    }.font(.subheadline.weight(.semibold)).foregroundStyle(green)
                        .padding(.horizontal, 14).frame(minHeight: 44).background(green.opacity(0.10), in: Capsule())
                }.buttonStyle(.plain).accessibilityIdentifier("stations.alternative")
            }
            let sites = plan.stations
            let indices = plan.order(driving: byTime)
            VStack(spacing: 0) {
                ForEach(indices, id: \.self) { index in
                    if index != indices.first { Divider().padding(.leading, 54) }
                    row(index, station: sites[index], model)
                }
            }.background(surface).clipShape(RoundedRectangle(cornerRadius: 21))
            if plan.count < plan.stations.count {
                Text("优先算 3 站，点其他站可继续比较。相邻站点可从列表选择。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ index: Int, station: NearbyStation, _ model: StationEnergy?) -> some View {
        let chosen = plan.selected == station
        let route = plan.routes[station.id]
        return Button { pick(station) } label: {
            HStack(spacing: 10) {
                pin(index, chosen: chosen).frame(width: 34)
                VStack(alignment: .leading, spacing: 5) {
                    Text(station.listName).font(.subheadline.weight(.semibold)).lineLimit(2)
                    if let route {
                        let value = model?.arrival(route.distance)
                        let low = value.map { $0 < reserve } ?? false
                        let path = byTime ? "驾车 " + distance(route.distance) : "驾车 \(route.minutes) 分钟"
                        Text(path + (value.map { " · " + arrivalText($0, low: low) } ?? ""))
                            .foregroundStyle(low ? Color.orange : Color.secondary)
                    } else {
                        let state = plan.failed.contains(station.id) ? "暂无路线" :
                            plan.queue.contains(station) ? "规划中" : plan.limited ? "稍后再试" : "点选规划"
                        Text((byTime ? "直线 " + distance(station.meters) + " · " : "") + state)
                            .foregroundStyle(.secondary)
                    }
                }.font(.caption).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 4) {
                    if byTime, let route {
                        Text("\(route.minutes) 分钟").font(.subheadline.weight(.semibold))
                    } else if !byTime {
                        Text("直线 " + distance(station.meters)).font(.footnote.weight(.semibold))
                    }
                    if let type = station.chargingLabel { Text(type).font(.caption.weight(.medium)).foregroundStyle(green) }
                }.fixedSize()
            }.monospacedDigit().padding(.vertical, 12).padding(.horizontal, 12)
                .contentShape(Rectangle()).background(chosen ? green.opacity(0.08) : Color.clear)
        }.buttonStyle(.plain).accessibilityIdentifier("stations.row.\(index)")
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func detail(_ station: NearbyStation, _ model: StationEnergy?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                pin(plan.stations.firstIndex(of: station) ?? 0, chosen: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(station.name).font(.headline).lineLimit(2).accessibilityIdentifier("stations.name")
                    if !station.address.isEmpty { Text(station.address).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                    HStack(spacing: 9) {
                        if let floor = station.parkingLevel { Label(floor, systemImage: "parkingsign.circle").foregroundStyle(.blue) }
                        if let type = station.chargingLabel { Label(type, systemImage: "bolt.fill").foregroundStyle(green) }
                        if station.brand == .zeekr {
                            Text(station.partnerLabel ? "合作或非自营" : station.selfOperatedLabel ? "站名标注自营" : "自营待核实")
                                .foregroundStyle(.secondary)
                        }
                    }.font(.caption.weight(.semibold))
                }.frame(maxWidth: .infinity, alignment: .leading)
                if #available(iOS 18, *), let place = station.place {
                    Button {
                        guard authorized, active, !store.roadSignal, plan.selected == station else { return }
                        mapItem = place.item
                    } label: {
                        Image(systemName: "info.circle").font(.title3).frame(width: 44, height: 44)
                    }.disabled(store.roadSignal)
                        .accessibilityLabel("系统地图站点详情").accessibilityIdentifier("stations.mapItem")
                }
            }
            if let route = plan.current {
                let value = model?.arrival(route.distance)
                let low = value.map { $0 < reserve } ?? false
                HStack(spacing: 8) {
                    metric("驾车距离", distance(route.distance))
                    metric("预计用时", "\(route.minutes) 分钟")
                    metric("预计到站", value.map { $0 < 0 ? "电量不足" : percent($0) } ?? "—",
                           tint: low ? .orange : value == nil ? .secondary : green)
                        .accessibilityIdentifier("stations.arrival")
                }.padding(.vertical, 2)
            } else {
                HStack {
                    Text("直线 " + distance(station.meters))
                    if plan.queue.contains(station) {
                        ProgressView().controlSize(.small)
                        Text("正在规划…")
                    } else {
                        Text("暂无驾车路线")
                        if !plan.limited {
                            Button("重试") { plan.select(station, retry: true) }
                                .frame(minHeight: 44).accessibilityIdentifier("stations.routeRetry")
                        }
                    }
                }.font(.footnote.weight(.medium))
            }
            explanation(model)
            if let mark = station.gunMarking {
                Text("站名标注 · " + mark).font(.caption).foregroundStyle(.secondary)
            }
            Button { openMap(station, lookup: true) } label: {
                HStack(spacing: 4) {
                    Text("余枪、现价和单枪功率待核实").foregroundStyle(Color(uiColor: .secondaryLabel))
                    Spacer(minLength: 0)
                    Text("高德查本站").fontWeight(.semibold)
                    Image(systemName: "arrow.up.right")
                }.font(.footnote).frame(minHeight: 40).contentShape(Rectangle())
            }.disabled(store.roadSignal).accessibilityIdentifier("stations.lookup")
            Divider()
            HStack(spacing: 8) {
                Button {
                    guard active, authorized, !store.roadSignal, plan.selected == station else { return }
                    charging = true
                } label: {
                    Label("补能试算", systemImage: "bolt.fill")
                        .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 32)
                }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(store.roadSignal).accessibilityIdentifier("stations.estimate")
                routeButton(station)
            }.lineLimit(1).minimumScaleFactor(0.76)
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(surface, in: RoundedRectangle(cornerRadius: 23)).privacySensitive()
    }

    private func metric(_ name: String, _ text: String, tint: Color = .primary) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(text).font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
                .foregroundStyle(tint).lineLimit(1).minimumScaleFactor(0.72)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func prepareHistory() async {
        let id = request
        let frames = store.frames, bills = store.bills
        let history = await Task.detached(priority: .userInitiated) {
            ChargeHistory(frames: frames, bills: bills, now: .now)
        }.value
        guard !Task.isCancelled, charging, active, authorized, id == request, !store.roadSignal else { return }
        chargeHistory = history
    }

    private func routeButton(_ station: NearbyStation) -> some View {
        Button { openMap(station) } label: {
            Label("高德路线", systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                .font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 32)
        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .disabled(store.roadSignal).accessibilityIdentifier("stations.route")
    }

    private func explanation(_ model: StationEnergy?) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3)) :
            AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if store.roadSignal {
                Text("检测到行驶信号，请停妥后再操作。").foregroundStyle(.orange)
            } else if let trip = plan.current {
                if let model, let value = model.arrival(trip.distance) {
                    let low = value < reserve
                    Text((low ? "低于预留 " : "预留 ") + percent(reserve) + (model.parked ? " · 驻车参考" : ""))
                        .fontWeight(.semibold).foregroundStyle(low ? Color.orange : green)
                    Text(store.basis)
                } else if store.syncError != nil {
                    Text("同步受阻，暂不估电量")
                } else if origin?.at != store.latest?.at {
                    Text("车位与电量上报时间不同")
                } else if store.rate == nil {
                    Text("等待有效行程后再估电量")
                } else {
                    Text("电量待更新，暂不估算")
                }
            } else { Text("只按驾车路线估算到站电量") }
        }.font(.caption).foregroundStyle(.secondary)
    }

    private func energy(at now: Date) -> StationEnergy? {
        guard authorized,let point=origin,store.syncError==nil,!store.roadSignal,
              let car=store.latest,car.at==point.at,let rate=store.rate,
              car.at<=car.checked,car.checked<=now,(0...900).contains(now.timeIntervalSince(car.at))
        else {return nil}
        return StationEnergy(soc:car.soc,kmPerPercent:rate,reserve:reserve,capacity:store.capacity)
    }

    private func arrivalText(_ value: Double, low: Bool) -> String {
        if value < 0 { return "电量不足" }
        return "到站 " + percent(value) + (low ? " 低于预留" : "")
    }
    private func percent(_ value: Double) -> String {
        StationMath.percent(value, reserve: reserve)
    }

    private func distance(_ m: Double) -> String {
        m < 1000 ? "\(Int(m.rounded())) m" : (m/1000).formatted(.number.precision(.fractionLength(1))) + " km"
    }
    private func suspend(remember: Bool = false) {
        var hint: StationReturn?
        if remember, active, authorized, let station = plan.selected, let origin {
            hint = StationReturn(station, origin: origin.mapCoordinate)
        }
        active = false
        reset()
        returning = hint
    }

    private func reset(keepOrigin: Bool = false, keepSearch: Bool = false) {
        mapItem = nil
        charging = false; chargeHistory = nil
        returning = nil
        if !keepOrigin { origin = nil }
        if !keepSearch { cached.removeAll() }
        plan.clear(keepRoutes: keepOrigin)
        request = UUID(); partial = false; focusRoute = false; zoomedIn = false; mapScale = 0
        notice = nil; issue = nil; camera = .automatic
    }

    private func fit(routeOnly: Bool = false) {
        guard let origin else { return }
        focusRoute = routeOnly
        if plan.stations.isEmpty {
            camera = .region(MKCoordinateRegion(center: origin.mapCoordinate, latitudinalMeters: meters*2.4, longitudinalMeters: meters*2.4))
            return
        }
        var box = MKMapRect(origin: MKMapPoint(origin.mapCoordinate), size: MKMapSize(width: 1, height: 1))
        for item in plan.stations where !routeOnly || item == plan.selected {
            box = box.union(MKMapRect(origin: MKMapPoint(item.coordinate), size: MKMapSize(width: 1, height: 1)))
        }
        if let line = plan.current?.polyline.boundingMapRect, !line.isNull, !line.isEmpty { box = box.union(line) }
        let pad = max(max(box.width, box.height) * 0.36, 130 * MKMapPointsPerMeterAtLatitude(origin.mapCoordinate.latitude))
        camera = .rect(box.insetBy(dx: -pad, dy: -pad))
    }

    private func pick(_ station: NearbyStation) {
        guard active, authorized, plan.stations.contains(station) else { return }
        plan.select(station)
        selection += 1
        fit(routeOnly: true)
    }

    private func search(id: UUID) async {
        notice = nil
        let choice = filter, range = meters
        do {
            let point: VehiclePoint
            if let origin { point = origin } else { point = try await store.position() }
            guard !Task.isCancelled, active, authorized, id == request else { return }
            origin = point
            fit()
            let result: StationResults
            let hit = cached[choice].flatMap { (0...300).contains(-$0.at.timeIntervalSinceNow) ? $0.results : nil }
            if let hit {
                result = hit
            } else {
                try await Task.sleep(for: .milliseconds(180))
                result = try await NearbySearch.stations(center: point.mapCoordinate, radius: range, filter: choice)
            }
            guard !Task.isCancelled, active, authorized, id == request, filter == choice, range == meters else { return }
            if !result.partial && hit == nil {
                cached[choice] = (Date(), result)
            }
            partial = result.partial
            let resume = returning?.match(in: result.stations, origin: point.mapCoordinate)
            returning = nil
            plan.load(result.stations, filter: choice, resume: resume)
            if result.stations.isEmpty {
                notice = choice == .usual ? "附近暂未找到所选的三家运营商。" : "范围内暂未找到" + choice.keyword + "。"
            } else { fit(routeOnly: resume != nil) }
        } catch {
            guard !Task.isCancelled, active, authorized, id == request else { return }
            if origin == nil {
                notice = (error as? VehicleLinkError ?? .offline).positionMessage
            } else {
                notice = "系统地图暂时无法查站。可稍后刷新或用高德搜站。"
            }
        }
    }

    private func directions(_ station: NearbyStation, id: UUID) async {
        guard let origin, active, authorized, id == request else { return }
        do {
            try await Task.sleep(for: .milliseconds(240))
            guard plan.next == station, id == request else { return }
            let route = try await NearbySearch.route(from: origin.mapCoordinate, to: station)
            guard !Task.isCancelled, active, authorized, id == request, plan.next == station else { return }
            plan.finish(station, route: route)
            if plan.selected == station, !camera.positionedByUser { fit(routeOnly: focusRoute) }
        } catch {
            guard !Task.isCancelled, active, authorized, id == request else { return }
            plan.finish(station, route: nil, throttled: (error as? MKError)?.code == .loadingThrottled)
        }
    }

    private func openMap(_ station: NearbyStation?, search: StationFilter? = nil, lookup: Bool = false) {
        guard active, !store.roadSignal else { return }
        let url: URL?
        if let station {
            guard authorized, origin != nil, plan.selected == station else { return }
            url = lookup ? StationMath.placeURL(station) :
                StationMath.routeURL(name: station.name, destination: station.coordinate)
        } else {
            url = StationMath.searchURL(center: authorized ? origin?.mapCoordinate : nil, radius: meters, filter: search ?? filter)
        }
        guard let url, url.scheme == "iosamap", url.host == (station == nil || lookup ? "poi" : "path") else {
            issue = "地图链接未通过校验。"; return
        }
        guard let app = URL(string: "iosamap://"), UIApplication.shared.canOpenURL(app) else {
            issue = "未检测到高德地图 App，请安装后重试。"; return
        }
        #if !targetEnvironment(simulator)
        let id = request
        UIApplication.shared.open(url) { ok in
            if !ok, id == request { issue = "无法打开高德地图，请稍后重试。" }
        }
        #endif
    }
}

private extension View {
    func stationAlert(_ message: Binding<String?>) -> some View {
        alert("高德地图", isPresented: Binding(get: { message.wrappedValue != nil },
                                        set: { if !$0 { message.wrappedValue = nil } })) {
            Button("知道了", role: .cancel) { message.wrappedValue = nil }
        } message: { Text(message.wrappedValue ?? "") }
    }
    @ViewBuilder func stationPlace(_ item: Binding<MKMapItem?>) -> some View {
        if #available(iOS 18, *) { self.mapItemDetailSheet(item: item, displaysMap: true) }
        else { self }
    }
}
