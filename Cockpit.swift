import SwiftUI
import Combine
import PhotosUI
import UniformTypeIdentifiers
import Charts

private let base = Color(uiColor:.systemGroupedBackground)
private let surface = Color(uiColor:.secondarySystemGroupedBackground)
private let dim = Color.secondary
private let energy = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(red:0.43,green:0.93,blue:0.77,alpha:1) : UIColor(red:0.0,green:0.46,blue:0.33,alpha:1) })
private extension View {
    @ViewBuilder func liquid() -> some View {
        if #available(iOS 26,*) {
            self.glassEffect(.regular.interactive(), in: Capsule())
        } else { self.background(.regularMaterial,in: Capsule()) }
    }
    func numberStyle(_ size:CGFloat,_ weight:Font.Weight = .medium) -> some View {
        font(.system(size:size,weight:weight,design:.rounded)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.64)
    }
    func slab() -> some View {
        padding(18).frame(maxWidth:.infinity,alignment:.leading)
            .background(surface,in:RoundedRectangle(cornerRadius:24,style:.continuous))
            .shadow(color:.black.opacity(0.032),radius:15,y:5)
    }
}
private struct EmbeddedTool:UIViewRepresentable {
    let browser:UIView
    func makeUIView(context:Context)->UIView {browser}
    func updateUIView(_ uiView:UIView,context:Context){}
}
private enum Overlay: String,Identifiable {case link,appearance,model;var id:String{rawValue}}

struct Cockpit: View {
    @ObservedObject var store: DriveStore
    @AppStorage("trip.km") private var km=0.0
    @AppStorage("trip.round") private var round=false
    @AppStorage("trip.reserve") private var reserve=15.0
    @ObservedObject var relay:ControlRelay
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var connectedNote:String?
    @State private var showControls=false
    @State private var toolsExpanded=false
    @State private var showCommute=false
    @AppStorage("commute.open.v1") private var commuteOpen=0.0
    @State private var showPosition=false
    @State private var showStations=false
    @State private var billDraft:NewPaidBill.Draft?
    @State private var compareStations=false
    @State private var askMap=false
    @State private var findStations=false
    private func map(stations:Bool) {
        guard store.automaticChecks else {
            if stations && !store.isDemo {tool("stations")} else {overlay = .link}
            return
        }
        findStations=stations
        askMap=true
    }
    @State private var selected:DuoPart?
    @State private var duoViewer=false
    @StateObject private var weather=DuoWeather()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("garage.pose") private var position=0
    @AppStorage("garage.background") private var backdrop="bund"
    @AppStorage("garage.framing") private var framing=0
    @State private var showTelemetry=false
    @State private var foreground=true
    @State private var showReports=false
    @State private var showScenes=false
    @State private var sceneKM=0.0
    @State private var energyMonth=""
    @State private var lookback=7
    @AppStorage("energy.km") private var forecastKM=100.0
    @AppStorage("energy.days") private var forecastDays=1
    @State private var overlay:Overlay?
    @State private var selection:PhotosPickerItem?
    @State private var imageError:String?
    @Environment(\.colorScheme) private var scheme
    private var car:CarReading? {store.latest}
    private var distance:Int? {store.estimate(reserve:reserve)}
    private var light:Bool { scheme == .light }
    private var blue:Color {light ? Color(red:0,green:0.36,blue:0.78):Color(red:0.43,green:0.79,blue:1)}
    private func jump(_ page:Deck) {
        if store.toolPage != nil {store.closeTool()}
        store.tab=page
    }
    private func tool(_ name:String) {
        if store.isDemo {overlay = .link} else {store.openTool(name)}
    }
    private func reports() {
        if store.isDemo {overlay = .link} else {showReports=true}
    }
    private func readings() {
        if store.isDemo || store.automatic {showTelemetry=true} else {overlay = .link}
    }
    private var pages:some View {
        TabView(selection:$store.tab) {
            ForEach(Deck.allCases,id:\.self){page in
                content(page)
                .ignoresSafeArea(.keyboard,edges:page == .cost && billDraft != nil ? .bottom:[])
                .tabItem {Label(page.rawValue,systemImage:page.symbol)}
                .tag(page)
            }
        }
        .tint(blue)
        .onChange(of:store.tab){_,new in
            selected=nil
            if store.toolPage != nil && store.toolTab != new{store.closeTool()}
        }
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)){_ in
            foreground=true
            relay.foreground(store)
        }
        .onReceive(NotificationCenter.default.publisher(for:PhoneRefresh.changed).receive(on:RunLoop.main)){_ in
            if foreground && store.phoneLinked {Task {await store.refreshOwner(manual:false,cacheOnly:true)}}
        }
        .onChange(of:store.synced?.vehicle){_,_ in relay.clearReceipt()}
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)){_ in foreground=false}
        .task(id:foreground) {
            guard foreground else {return}
            while !Task.isCancelled {
                // A cancelled request may still be saving a refreshed session.
                // Do not skip an entire polling period on a quick app switch.
                while store.syncing {
                    do {try await Task.sleep(for:.milliseconds(200))} catch {return}
                }
                await store.refreshOwner(manual:false)
                let interval:TimeInterval=store.phoneLinked ? store.phoneInterval : 60
                let retry=store.phoneRetryAt?.timeIntervalSinceNow ?? 0
                let wait=retry>0 ? min(interval,retry+0.2) : interval
                do {try await Task.sleep(for:.seconds(wait))}catch {return}
            }
        }
    }
    private var sheets:some View {
        pages
        .fullScreenCover(isPresented:$showTelemetry){VehicleCenter(store:store)}
        .fullScreenCover(isPresented:$showReports){ReportImport(store:store)}
        .fullScreenCover(isPresented:$showScenes) {
            SceneView(store:store, distance:sceneKM) { value in
                forecastKM=value;forecastDays=1;store.section = .energy
                jump(.history)
            }
        }
        .fullScreenCover(isPresented:$showControls){ControlPanel(relay:relay,store:store)}
        .fullScreenCover(isPresented:$showCommute){CommuteView(store:store,relay:relay,reserve:reserve)}
        .onChange(of:commuteOpen,initial:true){_,stamp in
            guard stamp>0 else {return}
            commuteOpen=0
            if (0...60).contains(Date().timeIntervalSince1970-stamp),!relay.opening,!showControls {
                showCommute=true
            }
        }
        .alert("本次使用车辆位置？",isPresented:$askMap) {
            Button("取消",role:.cancel){}
            if findStations {Button("只做费用对比"){tool("stations")}}
            Button(findStations ? "查找附近充电站":"查看车辆位置") {
                guard store.automaticChecks else {return}
                if findStations {showStations=true} else {showPosition=true}
            }
        } message:{
            Text("仅本次打开地图时读取车端最近位置，交给系统地图查询地址、附近站点或路线。离开页面清除，不写入车况历史。点高德按钮时才会打开高德并传递相应地点。")
        }
        .fullScreenCover(isPresented:$showStations,onDismiss:{
            if compareStations {compareStations=false;tool("stations")}
        }){StationPanel(store:store,compare:{compareStations=true})}
        .fullScreenCover(isPresented:$showPosition){LocationPanel(store:store)}
        .sheet(item:$billDraft) {draft in
            NewPaidBill(kind:draft.kind,month:draft.month) {entry in
                if store.isDemo {store.bills.append(entry)} else {store.mutateBill(entry,nil)}
            }.tint(blue)
        }
        .sheet(item:$overlay){item in detail(item)}
        .alert("未能保存",isPresented:Binding(get:{store.bookError != nil},set:{if !$0{store.bookError=nil}})) {Button("知道了",role:.cancel){}} message:{Text(store.bookError ?? "")}
    }
    var body:some View {
        sheets
        .task(id:connectedNote) {
            guard connectedNote != nil else {return}
            do {try await Task.sleep(for:.seconds(5))} catch {return}
            connectedNote=nil
        }
        .onChange(of:backdrop){_,_ in selected=nil}
        .onChange(of:reserve){_,_ in if store.toolPage != nil {store.updateWeb()}}
        .fullScreenCover(isPresented:$duoViewer) {
            GarageViewer(angle:$position,background:$backdrop,store:store)
        }
        .task(id:backdrop+"|"+weather.city+"|"+(scenePhase == .active ? "on":"off")){
            guard backdrop=="weather",scenePhase == .active else {return}
            while !Task.isCancelled {
                await weather.update()
                do {try await Task.sleep(for:.seconds(60))} catch {return}
            }
        }
        .environmentObject(weather)
    }
    private var customPhoto:Bool {store.photo != nil && (backdrop.isEmpty || backdrop=="photo")}
    private var sceneKey:String {
        backdrop=="weather" ? weather.scene(at:weather.clock):GaragePlace.resolved(backdrop,dark:scheme == .dark)
    }
    private var night:Bool {customPhoto || GaragePlace.isNight(sceneKey)}
    private var sceneInk:Color {night ? .white:Color(red:0.06,green:0.13,blue:0.21)}
    private func inspect(_ part:DuoPart){
        if selected == part {selected=nil;return}
        selected=part
        if !customPhoto {
            if part == .tyres || part == .windows || part == .lock || part == .cabin {position=1}
            if part == .trunk {position=2}
        }
    }
    @ViewBuilder private func embedded(_ page:Deck, browser:UIView)->some View {
        VStack(alignment:.leading,spacing:0) {
            Button(action:store.closeTool){Label("返回"+page.rawValue,systemImage:"chevron.backward").font(.subheadline.weight(.medium)).padding(.horizontal,14).frame(height:36).liquid()}.padding(.leading,14).frame(height:46)
            EmbeddedTool(browser:browser)
        }.background(base)
    }
    private func content(_ page:Deck)->some View {
        GeometryReader { geo in
            let w=geo.size.width, h=geo.size.height
            let columns = w>=610 || (w>=550 && h<410)
            let left=(w*0.49).rounded()
            switch DuoLayout.inView(geo) {
            case .landscape:
                landscape(page,geo:geo)
            case .desk(let mid):
                desk(page,geo:geo,mid:mid)
            case .standard:
                ZStack{
                    base.ignoresSafeArea()
                    if store.toolPage != nil,store.toolTab==page,let browser=store.toolsView {
                        embedded(page,browser:browser)
                    } else if page == .home {
                        garage(width:w,height:h,wide:columns)
                    } else if columns {
                        HStack(spacing:0){
                            pane(page,.leading,width:left,height:h)
                            pane(page,.trailing,width:w-left,height:h)
                        }
                    } else {pane(page,.compact,width:w,height:h)}
                }
            }
        }
    }

    private var sceneTitle:some View {
        Button{overlay = .appearance}label:{
            HStack(spacing:8){
                Text("ZEEKR").font(.system(size:16,weight:.bold)).tracking(2.4)
                Text(store.vehicle.model).font(.system(size:21,weight:.semibold))
                Image(systemName:"chevron.down").font(.caption.bold())
            }.lineLimit(1).minimumScaleFactor(0.75)
        }.accessibilityLabel("车辆与背景设置").accessibilityIdentifier("duo.appearance")
    }

    private var reportButton:some View {
        HStack(spacing:10){
            Button{overlay = .link}label:{
                Label(connectedNote ?? (store.isDemo ? "演示 · 连接车辆":(store.syncError != nil ? "同步异常 · 查看":store.currentNote)),systemImage:connectedNote != nil ? "checkmark.circle.fill":store.isDemo ? "play.circle":"clock")
                    .font(.footnote.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
                    .frame(minHeight:44).contentShape(Rectangle())
            }.accessibilityIdentifier(connectedNote == nil ? "duo.sync":"direct.success")
            if !store.isDemo {
                Button { if store.connected {Task{await store.refreshOwner()}} else {overlay = .link} } label:{
                    Image(systemName:"arrow.clockwise").font(.body.weight(.medium)).frame(width:44,height:44)
                }.disabled(store.syncing).duoCapsule().accessibilityLabel("刷新车况")
            }
        }
    }
    private var readout:some View {
        GarageReadout(car:car,dark:night,compact:true)
    }
    private var sceneTools:some View {
        HStack(spacing:0) {
            Button{overlay = .appearance}label:{
                Image(systemName:"photo.on.rectangle").frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("更换背景").accessibilityValue(customPhoto ? "本机照片":GaragePlace.name(sceneKey))
            if !customPhoto {
                Divider().frame(height:16)
                Menu{
                    ForEach(0..<3,id:\.self){index in
                        Button(["前侧","正侧","后侧"][index]){position=index;selected=nil}
                    }
                    Divider()
                    Button("全屏赏车"){duoViewer=true}
                }label:{
                    Image(systemName:"rotate.3d").frame(width:44,height:44).contentShape(Rectangle())
                }.menuIndicator(.hidden).accessibilityLabel("切换视角或全屏赏车")
                    .accessibilityValue(["前侧","正侧","后侧"][min(2,max(0,position))]).accessibilityIdentifier("duo.pose")
            }
            Divider().frame(height:16)
            Menu{
                ForEach(DuoPart.allCases){part in
                    Button {inspect(part)} label:{Label(part.rawValue,systemImage:part.symbol)}
                }
                Divider()
                Button("车况中心"){readings()}
            }label:{
                Image(systemName:"car.side").frame(width:44,height:44).contentShape(Rectangle())
            }.menuIndicator(.hidden).accessibilityLabel("选择车辆部位").accessibilityIdentifier("duo.parts")
        }.font(.system(size:17,weight:.medium)).padding(.horizontal,4)
    }
    private func cockpitStage(_ geo:GeometryProxy,height:CGFloat,left:CGFloat,desk:Bool)->some View {
        let width=geo.size.width
        let inset=geo.safeAreaInsets
        let center=(width+left)/2
        let full=CGSize(width:width+inset.leading+inset.trailing,height:height+inset.top+(desk ? 0:inset.bottom))
        let carWidth=desk ? min(width*0.63,(height-100)*2.1):min((width-left)*0.79,height*0.72)
        return DuoStage(store:store,background:backdrop,size:full,
                        centerX:center+inset.leading,floorY:height-(desk ? 26:144)+inset.top,
                        carWidth:max(160,carWidth),selected:selected,inspect:inspect)
            .frame(width:width,height:height,alignment:.topLeading)
            .offset(x:-inset.leading,y:-inset.top)
    }

    @ViewBuilder private func signalCards(_ s:DuoSignals)->some View {
        if let part=selected,part != .charge || (!s.isCharging && s.plugged != true) {
            DuoPartPanel(part:part,signals:s,close:{selected=nil},
                         tyresOnCar:!customPhoto && !typeSize.isAccessibilitySize)
        }
        if s.isCharging || s.plugged==true {
            if selected == .charge {
                DuoChargeCard(signals:s,capacity:store.capacity,frames:store.frames,battery:store.latest?.batteryText ?? "—",close:{selected=nil})
            } else if selected == nil {
                Button {inspect(.charge)} label:{
                    VStack(alignment:.leading,spacing:7) {
                        HStack {
                            let old=s.statusAt.map{Date().timeIntervalSince($0)>180} ?? true
                            Label(s.isCharging ? (old ? "上报时充电中":"充电中"):"已接充电枪",systemImage:"bolt.fill")
                                .font(.subheadline.weight(.semibold))
                            Spacer(minLength:4)
                            if s.isCharging,!old,let power=s.powerKW {
                                Text("约 "+String(format:"%.1f kW",power)).monospacedDigit()
                                    .font(.subheadline.weight(.medium))
                            }
                            Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                        if s.isCharging {
                            LiveChargeTime(signals:s,capacity:store.capacity,segment:nil,compact:true)
                        }
                    }.duoCard(.teal)
                }.buttonStyle(.plain).accessibilityHint("查看充电上报与进度").accessibilityIdentifier("garage.chargeSummary")
            }
        }
    }
    private func notice(_ s:DuoSignals)->(text:String,findStation:Bool)? {
        let needsCharge = !s.isCharging && s.plugged != true && !store.stale && store.latest.map({$0.soc<=reserve})==true
        let findStation = needsCharge && !s.isMoving && !store.roadSignal && store.automaticChecks && store.syncError==nil
        let text:String? = {
            if s.isMoving {return store.roadSignal ? nil:"行驶中 · 停妥后再操作"}
            if needsCharge {return findStation ? "已达预留电量 · 找充电站" : "电量已达预留，请安排补能"}
            if s.trunkOpen==true {return "上次上报 · 尾门开启"}
            if s.windows.contains(true) {return "上次上报 · 有车窗未关严"}
            if s.locked==false {return "上次上报 · 车门未锁"}
            return nil
        }()
        return text.map{($0,findStation)}
    }
    @ViewBuilder private func vehicleState(_ s:DuoSignals) -> some View {
        if let (text,findStation)=notice(s) {
            Button {
                if findStation {map(stations:true)} else {readings()}
            } label:{
                Label(text,systemImage:findStation ? "ev.charger.fill" : s.isMoving ? "car.side":"exclamationmark.circle")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity,alignment:.leading)
            }.buttonStyle(.plain).duoCard(.orange)
        }
    }
    private func homeSummary(_ s:DuoSignals,desk:Bool)->some View {
        VStack(alignment:.leading,spacing:12) {
            signalCards(s)
            vehicleState(s)
            VStack(spacing:0) {
                overview(compact:true,links:!desk)
                Divider().padding(.horizontal,16)
                SentryBar(store:store,relay:relay,compact:true,embedded:true)
            }.background(.regularMaterial,in:RoundedRectangle(cornerRadius:24,style:.continuous))
            VStack(spacing:0) {
                CommuteEntry(store:store,inline:true) {showCommute=true}
                Divider().padding(.horizontal,16)
                DisclosureGroup(isExpanded:$toolsExpanded) {
                    tools
                } label:{
                    Label("用车工具",systemImage:"square.grid.2x2")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth:.infinity,minHeight:44,alignment:.leading).contentShape(Rectangle())
                }.padding(.horizontal,17).padding(.vertical,3)
            }.background(.regularMaterial,in:RoundedRectangle(cornerRadius:24,style:.continuous))
            if hasTrend {trend}
        }
    }
    @ViewBuilder private func panel(_ page:Deck,width:CGFloat,height:CGFloat,desk:Bool=false)->some View {
        if let part=selected,page != .home {
            ScrollView {
                TimelineView(.periodic(from:.now,by:15)){tick in
                    let s=DuoSignals(store:store,now:tick.date)
                    VStack(spacing:14){
                        signalCards(s)
                        Button("返回"+page.rawValue){selected=nil}.buttonStyle(.bordered)
                    }.padding(12)
                }
            }.frame(width:width,height:height).id(part)
        } else if store.toolPage != nil,store.toolTab==page,let browser=store.toolsView {
            embedded(page,browser:browser).frame(width:width,height:height)
        } else if page == .home {
            ScrollView {
                TimelineView(.periodic(from:.now,by:20)){tick in
                    homeSummary(DuoSignals(store:store,now:tick.date),desk:desk)
                        .padding(.horizontal,2).padding(.vertical,2)
                }
            }.id(selected).scrollIndicators(.hidden).frame(width:width,height:height)
        } else {
            pane(page,.compact,width:width,height:height)
                .background(.regularMaterial,in:RoundedRectangle(cornerRadius:28))
                .clipShape(RoundedRectangle(cornerRadius:28))
        }
    }
    private func landscape(_ page:Deck,geo:GeometryProxy)->some View {
        let width=geo.size.width,height=geo.size.height
        let left=min(450,max(308,width*0.385))
        let inset:CGFloat=width>810 ? 18:10
        let right=width-left
        return ZStack(alignment:.topLeading){
            base.ignoresSafeArea()
            cockpitStage(geo,height:height,left:left,desk:false)
            HStack(spacing:0) {
                VStack(alignment:.leading,spacing:12) {
                    VStack(alignment:.leading,spacing:0) {
                        sceneTitle.frame(minHeight:44)
                        reportButton
                    }.foregroundStyle(sceneInk).padding(.leading,8)
                    panel(page,width:left-inset-6,height:max(220,height-128))
                        .environment(\.colorScheme,night && page == .home ? .dark:scheme)
                        .tint(night && page == .home ? Color.mint:blue)
                    Spacer(minLength:0)
                }.padding(.leading,inset).padding(.trailing,6).padding(.top,10)
                    .frame(width:left,height:height,alignment:.topLeading)
                VStack(spacing:10) {
                    readout.foregroundStyle(sceneInk).frame(maxWidth:.infinity,alignment:.trailing)
                    sceneTools.duoCapsule().frame(maxWidth:.infinity,alignment:.trailing)
                        .environment(\.colorScheme,night ? .dark:scheme).tint(sceneInk)
                    Spacer(minLength:0)
                    floatingControls.environment(\.colorScheme,night ? .dark:scheme)
                }.padding(.horizontal,14).padding(.top,16).padding(.bottom,14)
                    .frame(width:right,height:height)
            }
        }.frame(width:width,height:height,alignment:.topLeading)

    }
    private var floatingControls:some View {
        HomeControls(relay:relay,store:store,floating:true){showControls=true}
    }
    private func desk(_ page:Deck,geo:GeometryProxy,mid:CGFloat)->some View {
        let w=geo.size.width,h=geo.size.height
        let top=mid-8
        return VStack(spacing:0) {
            ZStack(alignment:.topLeading) {
                cockpitStage(geo,height:top,left:0,desk:true)
                HStack(alignment:.top) {
                    VStack(alignment:.leading,spacing:4){sceneTitle;reportButton}
                    Spacer(minLength:4)
                    readout
                }.foregroundStyle(sceneInk).padding(16)
            }.frame(width:w,height:top,alignment:.topLeading)
            VStack(spacing:8) {
                floatingControls.padding(.horizontal,14)
                HStack {
                    sceneTools.buttonStyle(.plain)
                    Spacer()
                    if page == .home {
                        if store.automaticChecks {
                            Button {map(stations:false)} label:{
                                Image(systemName:"mappin.and.ellipse").frame(width:44,height:44)
                            }.duoCapsule().accessibilityLabel("位置").accessibilityIdentifier("duo.location")
                        }
                        Button {map(stations:true)} label:{
                            Image(systemName:"ev.charger.fill").frame(width:44,height:44)
                        }.duoCapsule().accessibilityLabel("充电站").accessibilityIdentifier("duo.stations")
                    }
                    Button{readings()}label:{Image(systemName:"list.bullet").frame(width:44,height:44)}.duoCapsule().accessibilityLabel("车况中心")
                }.padding(.horizontal,14)
                panel(page,width:w-28,height:max(120,h-mid-185),desk:true)
            }.frame(width:w,height:h-top-16,alignment:.top).padding(.top,16)
        }.background(base.ignoresSafeArea())
    }
    private func pageAction(_ title:String,_ icon:String,iconOnly:Bool) -> some View {
        Group {
            if iconOnly {
                Image(systemName:icon).frame(width:44,height:44)
            } else {
                Label(title,systemImage:icon).font(.subheadline.weight(.medium))
                    .fixedSize(horizontal:true,vertical:false).padding(.horizontal,11).frame(height:44)
            }
        }.contentShape(Rectangle()).liquid().accessibilityLabel(title)
    }
    private func pane(_ page:Deck,_ side:DrivePanel,width:CGFloat,height:CGFloat)->some View {
        let inset:CGFloat=width<360 ? 13:18
        let short=height<410
        let icons=width<380 || typeSize >= .xLarge
        return ScrollView {
            VStack(alignment:.leading,spacing:19){
                if side != .trailing {
                    HStack(spacing:8) {
                        Text(page.rawValue).font(.system(size:short ? 25:30,weight:.bold)).tracking(-0.6).fixedSize()
                        if store.isDemo {
                            Button {overlay = .link} label:{
                                Label("演示",systemImage:"play.circle").font(.system(size:13,weight:.medium)).fixedSize()
                                    .padding(.horizontal,10).frame(height:28)
                                    .background(.tint.opacity(0.10),in:Capsule()).frame(minHeight:44).contentShape(Rectangle())
                            }.accessibilityLabel("演示数据，连接我的车")
                        }
                        Spacer(minLength:0)
                        if page == .history || page == .route {
                            Button {
                                sceneKM=page == .route ? km*(round ? 2:1) : forecastKM
                                showScenes=true
                            } label: {
                                pageAction("场景","cloud.sun",iconOnly:icons)
                            }.accessibilityIdentifier("scenes.open")
                        }
                        if page == .history {
                            Button {reports()} label: {
                                pageAction("导入","square.and.arrow.down",iconOnly:icons)
                            }.accessibilityIdentifier("history.import")
                        }
                    }.padding(.horizontal,inset+2).padding(.top,short ? 5:16)
                }
                VStack(alignment:.leading,spacing:16) {
                    switch page {
                    case .home: EmptyView()
                    case .history:
                        if side != .trailing {
                            Picker("历史分类",selection:$store.section){
                                ForEach(HistorySection.allCases,id:\.self) {kind in Text(kind.rawValue).tag(kind)}
                            }.pickerStyle(.segmented)
                        }
                        if store.section == .energy {
                            if store.automatic && store.consumption.months.isEmpty {
                                if side != .leading {
                                    VStack(alignment:.leading,spacing:12) {
                                        Label("自动采集",systemImage:"chart.xyaxis.line").font(.headline)
                                        LabeledContent("不同上报",value:"\(store.journey.points.count) 次")
                                        LabeledContent("已观测里程",value:store.journey.observedKM.formatted(.number.precision(.fractionLength(0...1)))+" km")
                                        DisclosureGroup("哪些行程会用于校准？") {
                                            Text("相邻上报不超过 10 分钟，连续行驶至少 20 km 且电量下降至少 10 个百分点。未观测的时段不补算。").font(.footnote).foregroundStyle(.secondary)
                                        }.font(.subheadline)
                                        Button("查看电量与里程"){store.section = .rides}
                                    }.slab()
                                }
                                if side != .trailing {trend}
                            } else {
                                EnergyPane(model:store.consumption,scenes:store.scenes,panel:side,month:$energyMonth,km:$forecastKM,days:$forecastDays)
                            }
                            if side != .trailing,let rate=store.journey.suggestedRate,rate>0 {
                                VStack(alignment:.leading,spacing:9){
                                    Label("近期行驶对照",systemImage:"gauge.with.dots.needle.33percent").font(.headline)
                                    Text(String(format:"%.1f kWh/100 km",store.capacity/rate)).numberStyle(24,.semibold)
                                    Text(String(format:"%d 段 · %.1f km。按 %@ kWh 标称容量与电量降幅换算，不计入月报。",store.journey.eligibleCount,store.journey.eligibleKM,store.capacityText)).font(.caption).foregroundStyle(.secondary)
                                    Button("核对行驶区间"){store.section = .rides}
                                }.slab()
                            }
                            if side != .trailing {commuteEntry}
                        } else if store.section == .usage {
                            UsageInsights(journey:store.journey,panel:side,days:$lookback,setup:{ value in
                                km=value;round=false;jump(.route)
                            })
                        } else if store.section == .rest {
                            RestInsights(journey:store.journey,panel:side,capacity:store.capacity,capacityText:store.capacityText)
                        } else {
                            if side != .trailing, !store.importedTrips.isEmpty {
                                Button {reports()} label:{
                                    Label("导入的行程 · \(store.importedTrips.count) 次",systemImage:"list.bullet.rectangle")
                                }.slab()
                            }
                            HistoryPane(journey:store.journey,picked:$store.picked,panel:side,toggle:store.toggle)
                        }
                    case .route:
                        RoutePane(panel:side,soc:car?.soc,rate:store.rate,basis:store.basis,km:$km,round:$round,reserve:$reserve,stale:store.stale,sourceTime:store.currentNote,demo:store.isDemo,capacity:store.capacity,capacityText:store.capacityText,openStations:{map(stations:true)})
                        if side != .trailing {commuteEntry}
                        if side != .leading {
                            if !store.isDemo && !store.automatic {
                                Label("尚未开启自动同步。请前往「更多 → 自动同步」连接车辆。",systemImage:"info.circle").font(.footnote).foregroundStyle(.secondary).slab()
                            } else {
                                ArrivalReview(journey:store.journey,km:km,round:round,reserve:reserve,rate:store.rate,
                                              archive:Binding(get:{store.arrivalLog},set:{store.saveArrival($0)}))
                            }
                        }
                    case .cost:
                        CostPane(panel:side,bills:store.bills,draft:$billDraft,remove:{id in if store.isDemo {store.bills.removeAll{$0.id==id}} else {store.mutateBill(nil,id)}},openDetails:{tool("cost")},desk:short,reports:store.consumption.months)
                    case .more:more(side)
                    }
                }.padding(.horizontal,inset)
                    .padding(.top,side == .trailing ? (short ? 8:20):0)
            }
            .padding(.bottom,26)
            .frame(maxWidth:.infinity,alignment:.leading)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .frame(width:max(1,width),height:max(1,height))
    }
    private func garage(width:CGFloat,height:CGFloat,wide:Bool)->some View {
        let inset:CGFloat=wide ? 22:16
        return ScrollView {
            TimelineView(.periodic(from:.now,by:20)) { tick in
                let signals=DuoSignals(store:store,now:tick.date)
                let priority=selected==nil && (signals.isCharging || signals.plugged==true || notice(signals) != nil)
                VStack(spacing:0) {
                    VStack(spacing:0) {
                        GarageHero(store:store,background:$backdrop,width:width,height:height,
                            appearance:{overlay = .appearance},sync:{overlay = .link},inspect:readings,selected:selected,inspectPart:inspect,connectedNote:connectedNote)
                        VStack(spacing:12) {
                            if !store.isDemo && (!store.connected || store.syncError != nil) {
                                Button {overlay = .link} label:{
                                    HStack(spacing:10) {
                                        Image(systemName:"exclamationmark.circle").foregroundStyle(.orange)
                                        Text(store.syncHint).font(.footnote.weight(.medium)).fixedSize(horizontal:false,vertical:true)
                                        Spacer(minLength:0)
                                        Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                                    }.padding(.horizontal,14).frame(minHeight:48).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityHint("查看自动同步与连接设置")
                                    .background(surface,in:RoundedRectangle(cornerRadius:18))
                            }
                            signalCards(signals)
                            vehicleState(signals)
                            HomeControls(relay:relay,store:store){showControls=true}
                            if priority {
                                quickLinks(compact:width<530).padding(.vertical,6)
                            } else {
                                overview(compact:width<530)
                                    .background(surface,in:RoundedRectangle(cornerRadius:26,style:.continuous))
                            }
                        }.padding(.horizontal,inset)
                    }.frame(minHeight:height,alignment:.top)
                    VStack(spacing:12) {
                        if priority {overview(compact:width<530,links:false).background(surface,in:RoundedRectangle(cornerRadius:24))}
                        commuteEntry
                        if store.pendingShot && !store.automatic {action("doc.viewfinder","核对快捷指令截图","在本机确认读数"){tool("home")}.slab()}
                        if let error=store.lastError {action("exclamationmark.circle","本机记录",error){overlay = .link}.slab()}
                        if wide && hasTrend {
                            HStack(alignment:.top,spacing:14){
                                trend.frame(maxWidth:.infinity)
                                homeActions.frame(maxWidth:.infinity)
                            }
                        } else {
                            homeActions
                            if hasTrend {trend}
                        }
                    }.padding(.horizontal,inset).padding(.top,12).padding(.bottom,24)
                }.frame(width:width)
            }
        }.scrollIndicators(.hidden)
        .refreshable {await store.refreshOwner()}
        .scrollClipDisabled()
        .frame(width:width,height:height)
        // Allow the scene to extend under the status area and the side tab bar.
        .mask { Rectangle().padding([.horizontal,.top],-100).padding(.bottom,-10) }
    }

    private func quickLinks(compact:Bool)->some View {
        func quick(_ icon:String,_ title:String,_ color:Color,_ action:@escaping ()->Void)->some View {
            Button(action:action){
                let layout=compact && typeSize < .xxLarge ? AnyLayout(VStackLayout(spacing:5)):AnyLayout(HStackLayout(spacing:7))
                layout {
                    Image(systemName:icon).font(.system(size:18,weight:.semibold)).frame(height:22)
                        .foregroundStyle(color)
                    Text(title).font(compact && typeSize < .xxLarge ? .caption.weight(.medium):.subheadline.weight(.medium))
                }.lineLimit(typeSize.isAccessibilitySize ? 2:1).minimumScaleFactor(0.8)
                    .frame(maxWidth:.infinity,minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        let layout=typeSize >= .xxLarge ? AnyLayout(VStackLayout(spacing:4)):AnyLayout(HStackLayout(spacing:2))
        return layout {
            quick("car.side.fill","车况",.blue){readings()}.accessibilityIdentifier("garage.telemetry")
            quick("chart.bar.fill","能耗",.indigo){store.section = .energy;jump(.history)}.accessibilityIdentifier("garage.energy")
            if store.automaticChecks {
                quick("location.fill","位置",.orange){map(stations:false)}.accessibilityIdentifier("garage.location")
            }
            quick("ev.charger.fill","充电站",energy){map(stations:true)}.accessibilityIdentifier("garage.stations")
        }.padding(.horizontal,6)
    }
    private func overview(compact:Bool,links:Bool=true) -> some View {
        VStack(spacing:10) {
            TimelineView(.everyMinute) { _ in
                let month=store.monthlyDistance(at:Date())
                if distance == nil && (month.km == nil || (month.partial && month.km == 0)) {
                    Button {overlay = .model} label:{
                        HStack {
                            Label("续航设置",systemImage:"road.lanes")
                            Spacer(minLength:6)
                            Text(car == nil ? "等待车辆上报":"行程积累中").font(.caption).foregroundStyle(.primary.opacity(0.68))
                            Image(systemName:"chevron.right").font(.caption.bold())
                        }.font(.subheadline).frame(minHeight:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("garage.range")
                } else {
                    let layout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:14)):AnyLayout(HStackLayout(spacing:16))
                    layout {
                        Button {overlay = .model} label:{
                            metric(store.stale && car != nil ? "上次估算":"可用续航",distance.map(String.init),hint:"预留"+reserve.formatted(.number.precision(.fractionLength(0...2)))+"%",
                                   empty:car == nil ? "待上报":"样本不足",tint:.tint)
                        }.accessibilityIdentifier("garage.range")
                            .accessibilityHint("调整到达预留，查看估算依据")
                        if !typeSize.isAccessibilitySize {
                            Rectangle().fill(.secondary.opacity(0.22)).frame(width:1,height:38)
                        }
                        Button {store.section = .energy;jump(.history)} label:{
                            metric(month.partial && month.km != nil ? "本月已记录":"本月里程",
                                   month.km.map{$0.formatted(.number.precision(.fractionLength(0...1)))},
                                   empty:"待记录",tint:.primary)
                        }.accessibilityIdentifier("garage.month").accessibilityHint("查看能耗与行程")
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal,16)
            if links {
                Divider().padding(.horizontal,14)
                quickLinks(compact:compact)
            }
        }
        .padding(.top,12).padding(.bottom,links ? 12:10)
    }

    private func metric(_ title:String,_ number:String?,hint:String?=nil,empty:String,tint:some ShapeStyle)->some View {
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:5) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(.primary)
                if let hint {Text(hint).font(.caption2)}
                Image(systemName:"chevron.right").font(.system(size:9,weight:.semibold))
            }.foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 2:1).minimumScaleFactor(0.78)
            if let number {
                HStack(alignment:.firstTextBaseline,spacing:4) {
                    Text(number).numberStyle(27,.semibold).foregroundStyle(tint)
                    Text("km").font(.system(size:13,weight:.medium)).foregroundStyle(.secondary)
                }
            } else {
                Text(empty).font(.subheadline.weight(.medium)).foregroundStyle(.secondary).frame(minHeight:30)
            }
        }.frame(maxWidth:.infinity,minHeight:48,alignment:.leading)
            .contentShape(Rectangle()).accessibilityElement(children:.combine)
    }

    private var hasTrend:Bool {
        guard let latest=store.journey.points.last else {return false}
        return store.journey.points.suffix(36).contains{$0.soc != latest.soc}
    }
    private var trend:some View {
        let rows=Array(store.journey.points.suffix(36))
        var running=0
        let groups=rows.indices.map { i -> Int in
            if i>0 && rows[i].at.timeIntervalSince(rows[i-1].at)>600 {running+=1}
            return running
        }
        let low=max(0,(rows.map(\.soc).min() ?? 1)-4)
        let high=min(100,(rows.map(\.soc).max() ?? 96)+4)
        return Button{store.section = .rides;jump(.history)} label:{
            VStack(alignment:.leading,spacing:12){
                HStack{
                    Label("电量变化",systemImage:"chart.xyaxis.line").font(.headline)
                    Spacer()
                    Text("\(rows.count) 条记录").font(.caption).foregroundStyle(.secondary)
                    Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
                }
                if rows.count>1,let first=rows.first,let last=rows.last,rows.allSatisfy({$0.soc==first.soc}) {
                    HStack(alignment:.firstTextBaseline){
                        Text(first.batteryText).numberStyle(31,.semibold).foregroundStyle(blue)
                        Text("读数稳定").font(.subheadline).foregroundStyle(.secondary)
                    }
                    HStack {
                        Text(first.at,style:.time)
                        Spacer()
                        Text(last.at,style:.time)
                    }.font(.caption).foregroundStyle(.secondary)
                } else if rows.count>1 {
                    Chart(rows.indices,id:\.self){i in
                        let point=rows[i]
                        AreaMark(x:.value("时间",point.at),yStart:.value("下界",low),yEnd:.value("电量",point.soc),series:.value("区间",groups[i]))
                            .foregroundStyle(LinearGradient(colors:[blue.opacity(0.24),blue.opacity(0)],startPoint:.top,endPoint:.bottom))
                        LineMark(x:.value("时间",point.at),y:.value("电量",point.soc),series:.value("区间",groups[i]))
                            .foregroundStyle(blue).lineStyle(StrokeStyle(lineWidth:2.4,lineCap:.round)).symbol(.circle).symbolSize(7)
                    }.chartYScale(domain:low...high).chartXAxis(.hidden).chartYAxis(.hidden).frame(height:54)
                    if let first=rows.first,let last=rows.last{
                        HStack{Text(first.at,style:.time); Text(first.batteryText); Spacer(); Text(last.batteryText);Text(last.at,style:.time)}.font(.caption2).foregroundStyle(.secondary)
                    }
                }else{
                    Text("收到下一条记录后显示变化").font(.subheadline).foregroundStyle(.secondary)
                }
            }.slab()
        }.buttonStyle(.plain)
    }
    private var commuteEntry:some View {
        CommuteEntry(store:store) {showCommute=true}
    }
    private var homeActions:some View {
        tools.padding(.horizontal,17).padding(.vertical,6).background(surface,in:RoundedRectangle(cornerRadius:24))
    }
    private var tools:some View {
        VStack(spacing:2){
            action("parkingsign.circle","停车计时",compact:true){tool("parking")}
                .accessibilityIdentifier("garage.parking")
            Divider()
            action("cloud.sun","场景试算",compact:true){sceneKM=km>0 ? km*(round ? 2:1):30;showScenes=true}
            Divider()
            action("calendar","用车规律",compact:true){store.section = .usage;jump(.history)}
            Divider()
            action("sun.max","出发简报",compact:true){tool("brief")}
        }
    }
    private var separator:some View { Divider() }
    private func action(_ icon:String,_ title:String,_ note:String="",compact:Bool=false,_ act:@escaping ()->Void)->some View {
        Button(action:act){
            HStack(spacing:14){
                Image(systemName:icon).frame(width:24).font(.system(size:19,weight:.medium)).foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:3){
                    Text(title).font(.body.weight(.medium))
                    if !note.isEmpty{Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)}
                }
                Spacer()
                Image(systemName:"chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }.padding(.vertical,compact ? 8:12).frame(minHeight:compact ? 44:50).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    @ViewBuilder private func more(_ side:DrivePanel)->some View {
        if side != .trailing {
            VStack(spacing:3){
                if store.isDemo {
                    action("car.side","车况演示"){showTelemetry=true}
                } else {
                    action("car.side","车况中心"){readings()}
                }
                action("square.and.arrow.down","导入历史"){reports()}
                action("fan.fill","车辆控制"){showControls=true}
                    .accessibilityIdentifier("more.controls")
                action("arrow.triangle.2.circlepath","自动同步",store.isDemo ? "连接我的车":store.syncHint){overlay = .link}
                action("photo.on.rectangle","爱车封面"){overlay = .appearance}
                action("waveform.path.ecg","个人续航"){overlay = .model}
                separator
                if store.automaticChecks {
                    action("mappin.and.ellipse","车辆位置","本次使用地图"){map(stations:false)}
                    action("ev.charger.fill","附近充电站"){map(stations:true)}
                }
                action("bolt.circle","充电站对比"){tool("stations")}
                action("parkingsign.circle","停车计时"){tool("parking")}
                action("gauge.with.dots.needle.67percent","停车掉电与胎压"){tool("health")}
            }.padding(.horizontal,16).padding(.vertical,6).background(surface,in:RoundedRectangle(cornerRadius:22))
        }
        if side != .leading{
            Text("工具与数据").font(.headline).padding(.leading,5)
            VStack(spacing:3){
                action("clock","通勤与常用地点"){tool("habits")}
                action("sun.max","出发简报"){tool("brief")}
                action("point.3.connected.trianglepath.dotted","可达距离"){tool("radius")}
                action("rectangle.split.2x1","自选双栏"){tool("board")}
                separator
                if !store.automatic && !store.isDemo {action("doc.viewfinder","旧版本机记录"){tool("home")}}
                action("externaldrive","备份与恢复","本机账本与工具记录"){tool("data")}
                action("square.grid.2x2","全部工具"){tool("more")}
            }.padding(.horizontal,16).padding(.vertical,6).background(surface,in:RoundedRectangle(cornerRadius:22))
        }
    }
    private func detail(_ item:Overlay)->some View {
        NavigationStack {
            Group {
                if item == .link {
                    VehicleSettings(store:store,connectedNote:$connectedNote){ first in
                        if first {energyMonth="";km=0;round=false;reserve=15;forecastKM=100;forecastDays=1}
                        overlay=nil
                    }
                } else {
                  List {
                   if item == .appearance {
                    if !(store.photo != nil && (backdrop.isEmpty || backdrop=="photo")) {
                        Section {
                            Picker("首页取景",selection:$framing) {
                                Text("场景推荐").tag(0)
                                Text("远景").tag(1)
                                Text("近景").tag(2)
                            }.pickerStyle(.segmented)
                        } header:{Text("首页取景")} footer:{
                            Text("推荐构图随背景调整。远景留出更多风景，近景突出车辆。全屏赏车独立缩放。")
                        }
                    }
                    Section {
                        GaragePicker(selection:$backdrop,photo:store.photo)
                    } header:{Text("选择背景")} footer:{Text("内置车图为 001 示意，可选取自己的照片作为封面。")}
                    if backdrop=="weather" {DuoWeatherSettings()}
                    if !store.isDemo {
                        Section {
                            PhotosPicker(selection:$selection,matching:.images){Label("选取本机照片",systemImage:"photo")}
                        if store.photo != nil {Button("删除本机封面照片",role:.destructive){do{try store.changePhoto(nil);if backdrop=="photo"{backdrop="auto"}}catch{imageError="未能恢复封面"}}}
                        if let imageError{Text(imageError)}
                        } footer:{ Text("仅在本机显示，不会随工具备份导出。") }
                    }
                } else {
                    Section {
                        ArrivalReserve(reserve:$reserve)
                    } footer:{
                        Text("可用续航按保留这部分电量估算，不会更改车辆充电设置。")
                    }
                    Section(store.basis){
                        if let rate=store.rate {
                            LabeledContent("每下降 1% 可行驶",value:String(format:"%.2f km",rate))
                            LabeledContent("预留后可用",value:distance.map{"\($0) km"} ?? "—")
                        }
                        LabeledContent("合格样本",value:"\(store.journey.eligibleCount) 段")
                        LabeledContent("样本里程",value:String(format:"%.1f km",store.journey.eligibleKM))
                        if let error=store.journey.dropMAE {
                            LabeledContent("实测回测 · \(store.journey.reviewed) 段",value:String(format:"平均差 %.1f 个百分点",error))
                            Text("累计实测降幅满 100 个百分点后，用此前合格行程预测下一段同等里程的电量消耗。仅统计合格区间，未计入短途、断档和手动排除的行程。").font(.footnote).foregroundStyle(.secondary)
                        }
                        if let blend=store.measuredEstimate,blend.measuredWeight<1 {
                            LabeledContent("实测权重",value:blend.measuredWeight.formatted(.percent.precision(.fractionLength(0...1))))
                            Text("先用历史月报的行驶电耗打底。合格行程累计每消耗 1 个百分点，实测权重就增加 1%，满 100 个百分点后只看实测。").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        DuoMonthCard(store:store,now:Date()){overlay=nil;store.section = .energy;jump(.history)}
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    }
                    Section {
                        DisclosureGroup("续航怎么算？") {
                            Text("连续行驶至少 20 km、电量下降至少 10 个百分点，按合格区间总里程除以总降幅。两次里程增长相隔超过 10 分钟、停车掉电达到 2 个百分点或电量回升时分段。途中补过电可在历史中排除。没有有效样本时，月报按标称 \(store.capacityText) kWh 折算。实际续航受天气、路况和用车习惯影响。")
                        }
                        Button("能耗模型"){overlay=nil;store.section = .energy;jump(.history)}
                        Button("查看行驶历史"){overlay=nil;store.section = .rides;jump(.history)}
                        if !store.isDemo {Button("手动校准与实测"){overlay=nil;tool("range")}}
                    }.font(.subheadline)
                }
                  }
                }
            }
            .navigationTitle(item == .link ? "自动同步":item == .model ? "个人续航":"爱车封面")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar{ToolbarItem(placement:.cancellationAction){Button("关闭"){overlay=nil}.disabled(item == .link && store.syncing)}}
            .onChange(of:selection){_,value in
                guard let value else{return}
                Task{
                    do{guard let bytes=try await value.loadTransferable(type:Data.self),bytes.count<=25*1024*1024 else{throw VehicleLinkError.invalid}
                        try store.changePhoto(bytes);backdrop="photo";selection=nil;overlay=nil
                    }catch{imageError="请换一张 25 MB 以内的照片"}
                }
            }
        }.tint(blue)
    }
    private func stamp(_ date:Date)->String {date.formatted(.dateTime.month(.defaultDigits).day().hour().minute())}
}

private struct VehicleSettings:View {
    @ObservedObject var store:DriveStore
    @Binding var connectedNote:String?
    let saved:(Bool)->Void
    @State private var challenge:Date?
    @State private var name=""
    @State private var kWh=""
    @State private var code=""
    @State private var choosing=false
    @State private var removing=false
    @State private var clearHistory=false
    @State private var pickerFailed=false
    @State private var phone=true
    private var usesPhone:Bool {!store.hasPair && (store.phoneLinked || (phone && store.phoneAvailable))}
    private var spec:VehicleSpec? {VehicleSpec(name,kWh)}
    private var codeLength:Int {code.trimmingCharacters(in:.whitespacesAndNewlines).utf8.count}

    var body:some View {
        List {
            if challenge == nil && store.phoneChoices.isEmpty {
                if !store.hasPair && !store.phoneLinked && store.phoneAvailable {
                    Section {
                        Picker("采集方式",selection:$phone){
                            Text("手机直连").tag(true)
                            Text("Mac 同步").tag(false)
                        }.pickerStyle(.segmented).disabled(store.syncing)
                    } footer: {
                        if store.automatic {
                            Text("两种方式各自保留自动记录和复盘，共用月报、账本和车控关联。请始终选择同一辆车。")
                        } else if phone {
                            Text("用这台 iPhone 读取车况，无需电脑在线。后台更新时间由 iOS 安排。")
                        }
                    }
                }
                if !usesPhone && !store.hasPair {
                    Section {
                        Label("车况由自己的 Mac 采集",systemImage:"macbook.and.iphone").font(.headline)
                        Text("先在 Mac 上运行下载包里的「Collector → 车主手记.command」。用已获授权的分享副账号登录，Mac 会把加密快照写到个人 iCloud 云盘。")
                        Text("两台设备需要登录同一 Apple 账户。车主自制，接入未经极氪官方授权，可能导致同号掉线或受限。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section {
                    LabeledContent("车型") {
                        TextField("例如 001、7X",text:$name)
                            .multilineTextAlignment(.trailing).autocorrectionDisabled()
                    }
                    HStack {
                        Text("标称电池容量")
                        TextField("按本车配置填写",text:$kWh).multilineTextAlignment(.trailing).keyboardType(.decimalPad)
                        Text("kWh").foregroundStyle(.secondary)
                    }
                    if spec==nil && !name.isEmpty && !kWh.isEmpty {
                        Text("车型最多 16 个字符，容量 10–250 kWh，最多两位小数。").font(.footnote).foregroundStyle(.orange)
                    }
                    if !store.isDemo,let spec,spec != store.vehicle {
                        Button("保存车辆信息"){store.saveVehicle(spec);saved(false)}
                    }
                } header: {Text("我的纯电车")} footer:{
                    Text("按实际配置填写。名称仅用于显示，不会切换车辆或快捷指令的目标。只连接与已有记录相同的车。")
                }
                .disabled(store.syncing)
            }
            if usesPhone {
                PhoneSetup(store:store,spec:spec,expiresAt:$challenge){first in
                    connectedNote=store.stale ? "已连接 · 上报较早":"已连接 · 已读取车况"
                    saved(first)
                }
            } else if store.hasPair {
                if store.connected {
                    Section {
                        SyncTimes(store:store)
                        Button("检查最新快照"){Task{await store.refreshOwner()}}.disabled(store.syncing)
                    } header: {Text("同步状态")}
                }
                Section {
                    Button("断开同步",role:.destructive){removing=true}.disabled(store.syncing)
                } footer:{Text("断开后保留已同步记录。若要切换手机直连，请先暂停 Mac 采集，再断开此处同步，避免同号登录互相影响。")}
            } else {
                Section {
                    SecureField("粘贴 Mac 显示的配对码",text:$code)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button {
                        pickerFailed=false;choosing=true
                    } label: {
                        if store.syncing {ProgressView()}
                        else {Label("选择同步文件夹并配对",systemImage:"folder.badge.plus")}
                    }.disabled(store.syncing || spec==nil || codeLength != 43)
                    if codeLength != 0 && codeLength != 43 {
                        Text("配对码应为 43 位。请勿输入极氪密码或短信验证码。").font(.footnote).foregroundStyle(.orange)
                    }
                    if pickerFailed {Text("文件夹选择失败，请确认云盘已经同步。").foregroundStyle(.orange)}
                } header:{Text("首次连接")} footer:{
                    Text("在 iCloud 云盘中选择「车主手记同步」文件夹。请勿选择云盘根目录。验证成功后自动退出演示，以后打开 App 即可同步。")
                }
            }
            if store.automatic && !usesPhone && !store.phoneHistory && !store.phoneLinked && !store.hasPair && !store.connected {
                Section {
                    Button("清除本机自动记录",role:.destructive){clearHistory=true}.disabled(store.syncing)
                } footer:{
                    Text("仅在 Mac 已删除旧绑定并重新创建时使用。会移除手机内自动采集的历史、区间选择与到达复盘。单纯更换配对码无需清除。")
                }
            }
            if let error=store.syncError ?? store.lastError, !usesPhone || (store.phoneLinked && store.syncError == nil && store.phoneChoices.isEmpty) {
                Section {Text(error).foregroundStyle(.orange)}
            }
        }
        .onAppear {
            if !store.isDemo {name=store.vehicle.model;kWh=store.capacityText}
        }
        .onChange(of:phone){_,_ in
            code="";pickerFailed=false
            store.cancelPhoneLogin()
        }
        .onDisappear {
            if usesPhone {store.cancelPhoneLogin()}
        }
        .scrollDismissesKeyboard(.interactively)
        .interactiveDismissDisabled(store.syncing)
        .confirmationDialog("断开这台手机的自动同步？",isPresented:$removing,titleVisibility:.visible){
            Button("断开同步",role:.destructive){Task{await store.unlinkOwner()}}
        }
        .alert("确认清除本机自动记录？",isPresented:$clearHistory){
            Button("取消",role:.cancel){}
            Button("清除记录",role:.destructive){store.forgetAutomaticHistory()}
        } message:{Text("该操作不能撤销。保留旧版本机手填记录、月报和账本。请勿将不同车辆的资料混用。")}
        .fileImporter(isPresented:$choosing,allowedContentTypes:[.folder]) { result in
            guard case let .success(url)=result,let spec else {pickerFailed=true;return}
            let first=store.isDemo,secret=code
            Task {
                if await store.connect(url,code:secret,spec:spec) {code="";saved(first)}
            }
        }
    }
}
