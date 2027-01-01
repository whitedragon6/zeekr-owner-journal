import SwiftUI
import UserNotifications

// A notice has no vehicle identity, command, or shortcut parameters.
enum CommuteNotices {
    static let heatID="commute.prepare.once",energyID="commute.consumption"
    static let watchKey="commute.watch.since",weatherKey="commute.daily",cityKey="commute.weather.city"
    private static let notified="commute.notified.day"
    static var isWatching:Bool {UserDefaults.standard.double(forKey:watchKey)>0}
    static var days:[String:Double] {UserDefaults.standard.dictionary(forKey:weatherKey) as? [String:Double] ?? [:]}

    static func allowed() async -> Bool {
        let center=UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized,.provisional,.ephemeral:return true
        case .notDetermined:return (try? await center.requestAuthorization(options:[.alert,.sound]))==true
        default:return false
        }
    }

    static func cancel(_ id:String) {
        let center=UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers:[id])
        center.removeDeliveredNotifications(withIdentifiers:[id])
    }

    static func disconnect() {
        UserDefaults.standard.removeObject(forKey:watchKey)
        UserDefaults.standard.removeObject(forKey:notified)
        cancel(heatID);cancel(energyID)
    }

    @MainActor static func observe(_ trips:ShortTripCheck,profile:CommuteProfile,frame:TelemetryFrame,now:Date) async {
        let defaults=UserDefaults.standard
        let day=CommuteWeather.day(now),since=defaults.double(forKey:watchKey)
        guard !Task.isCancelled,since>0,defaults.string(forKey:notified) != day,
              frame["speed"]==0,frame["gearAutoStatus"]==0,!frame.old(now),
              let last=trips.samples.first,last.end.timeIntervalSince1970>since,
              (0...900).contains(now.timeIntervalSince(last.end)),frame.at>=last.end,
              trips.evaluate(profile:profile,daily:days,now:now).high else {return}
        let content=UNMutableNotificationContent()
        content.title="短途用电偏高"
        content.body="多次短途的电量降幅超出个人参考。停妥后可查看对照和排查建议。"
        defaults.set(day,forKey:notified)
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier:energyID,content:content,trigger:nil))
            if !isWatching {cancel(energyID)}
        } catch {defaults.removeObject(forKey:notified)}
    }
}

struct CommuteEntry:View {
    @ObservedObject var store:DriveStore
    var inline=false
    let open:()->Void
    @AppStorage("commute.km") private var km=8
    var body:some View {
        let recent=store.shortTrips.evaluate(profile:store.comparisonProfile,daily:CommuteNotices.days,now:Date())
        let high=recent.high && !store.roadSignal && store.automaticChecks && store.syncError==nil && store.detailNote==nil && !store.stale
        let tint:Color=high ? .orange:.blue
        Button(action:open) {
            HStack(spacing:12) {
                Image(systemName:high ? "chart.line.uptrend.xyaxis":"thermometer.snowflake")
                    .font(.title3.weight(.medium)).foregroundStyle(tint)
                    .frame(width:38,height:38).background(tint.opacity(0.11),in:Circle())
                VStack(alignment:.leading,spacing:3) {
                    Text(high ? "短途通勤 · 用电偏高":"短途通勤").font(inline ? .subheadline.weight(.semibold):.headline)
                    Text(high ? "查看最近的电量变化":"单程 \(km) km · 暖车与续航")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
            }.padding(.horizontal,15).padding(.vertical,10)
                .background { if !inline {RoundedRectangle(cornerRadius:22,style:.continuous).fill(Color(uiColor:.secondarySystemGroupedBackground))} }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("commute.open")
    }
}

struct CommuteView:View {
    @ObservedObject var store:DriveStore
    @ObservedObject var relay:ControlRelay
    let reserve:Double
    @Environment(\.dismiss) private var dismiss
    @State private var foreground=true
    @State private var section:Int?=0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var surface
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("commute.km") private var km=8
    @AppStorage(CommuteNotices.watchKey) private var since=0.0
    @State private var round=false
    @State private var continued=false
    @State private var explaining=false
    @State private var departure:Date?
    @State private var reminder:Date?
    @State private var busy=false
    @State private var message:String?
    @State private var weather:CommuteWeather?
    @AppStorage(CommuteNotices.cityKey) private var city=""
    @State private var fetching=false
    @State private var retry=0
    @State private var forcedCold=false
    @State private var custom:OwnerClimate?
    @AppStorage(OwnerClimate.key) private var savedClimate:String?
    private var selected:OwnerClimate? {custom ?? savedClimate.flatMap(OwnerClimate.init(rawValue:))}
    @MainActor private static var cached:(city:String,report:CommuteWeather)?

    private var trip:Double {Double(min(10,max(1,km)))*(round ? 2:1)}
    private var accent:Color {scheme == .dark ? .cyan:Color(red:0,green:0.34,blue:0.72)}
    private var heat:Color {scheme == .dark ? .orange:Color(red:0.68,green:0.26,blue:0.04)}
    private func num(_ v:Double,_ places:Int=1)->String {
        v.formatted(.number.precision(.fractionLength(0...places)))
    }
    private func time(_ t:Date)->String {
        var style=Date.FormatStyle().hour(.twoDigits(amPM:.omitted)).minute(.twoDigits)
        style.timeZone=CommuteWeather.zone;style.locale=Locale(identifier:"zh_CN")
        return (CommuteWeather.day(t)==CommuteWeather.day(Date()) ? "":"明天 ")+t.formatted(style)
    }

    var body:some View {
        NavigationStack {
            TimelineView(.everyMinute) { _ in
                GeometryReader { geo in
                    let now=Date()
                    let when=max(now,departure ?? now)
                    let forecast=weather.flatMap{$0.usable(now) ? $0:nil}
                    let outside=forecast?.outside(at:when,now:now)
                    let s=DuoSignals(store:store,now:now)
                    let remote=store.remoteClimate.flatMap{ flag -> Bool? in
                        guard store.automaticChecks,store.syncError==nil,store.detailNote==nil,
                              let f=store.matchedFrame,f.at==flag.at,!f.old(now),now.timeIntervalSince(flag.at)<=180 else {return nil}
                        return flag.on
                    }
                    let advice=WarmupAdvice(now:now,departure:when,outside:outside,freshCabin:s.cabin,remote:remote,target:selected?.temperature ?? OwnerClimate.original.temperature)
                    let mean=forecast?.daily[CommuteWeather.day(when)]
                    let wide=geo.size.width>=605 && !typeSize.isAccessibilitySize
                    Group {
                        if case let .desk(mid)=DuoLayout.inView(geo),wide {
                            VStack(spacing:12) {
                                row {warmup(now,when,outside,advice,dense:true)} right:{estimate(now,mean,dense:true)}
                                    .frame(height:max(175,mid-6))
                                row {air(advice)} right:{monitor(now)}
                            }
                        } else if wide {
                            row {warmup(now,when,outside,advice);air(advice)}
                                right:{estimate(now,mean);monitor(now)}
                        } else {
                            compact(geo,now,when,outside,advice,mean)
                        }
                    }
                }
            }
            .background(LinearGradient(colors:[accent.opacity(0.14),Color(uiColor:.systemGroupedBackground),heat.opacity(0.045)],
                                       startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea())
            .toolbar(.hidden,for:.navigationBar)
            .safeAreaInset(edge:.top,spacing:0) {
                HStack {
                    Text("短途通勤").font(.title3.bold())
                    Spacer()
                    Button {dismiss()}label:{
                        Text("完成").font(.body.weight(.medium)).frame(minWidth:68,minHeight:44).commutePill()
                    }.buttonStyle(.plain).accessibilityIdentifier("commute.close")
                }.padding(.horizontal,18).padding(.vertical,6).background(.ultraThinMaterial)
            }
        }
        .environment(\.timeZone,CommuteWeather.zone)
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)){_ in foreground=false}
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didBecomeActiveNotification)){_ in foreground=true}
        .task(id:foreground) {if foreground {await pending()}}
        .task(id:"\(foreground)-\(retry)-\(city)") {
            guard foreground else {return}
            guard !city.isEmpty else {weather=nil;fetching=false;return}
            let selectedCity=city
            while !Task.isCancelled {
                if let cache=Self.cached,cache.city==city,cache.report.usable(Date()),Date().timeIntervalSince(cache.report.measured)<2700 {
                    weather=cache.report
                } else {
                    fetching=true
                    let next=await CommuteWeather.fetch(city:selectedCity)
                    guard !Task.isCancelled,city==selectedCity else {return}
                    if let next {
                        weather=next;Self.cached=(city,next)
                        let cutoff=CommuteWeather.day(Date().addingTimeInterval(-90*86400))
                        let merged=CommuteNotices.days.merging(next.daily){_,new in new}.filter{$0.key>=cutoff}
                        UserDefaults.standard.set(merged,forKey:CommuteNotices.weatherKey)
                        store.updateCommute()
                    }
                }
                fetching=false
                do {try await Task.sleep(for:.seconds(1800))}catch{return}
            }
        }
        .alert("短途通勤",isPresented:Binding(get:{message != nil},set:{if !$0{message=nil}})){
            Button("知道了",role:.cancel){}
        } message:{Text(message ?? "")}
    }

    private func compact(_ geo:GeometryProxy,_ now:Date,_ when:Date,_ outside:Double?,
                         _ advice:WarmupAdvice,_ mean:Double?) -> some View {
        ScrollView {
            VStack(spacing:14) {
                warmup(now,when,outside,advice).id(0)
                estimate(now,mean).id(1)
                air(advice).id(2)
                monitor(now).id(3)
            }.scrollTargetLayout().padding(.horizontal,14).padding(.top,10).padding(.bottom,32)
        }
        .scrollIndicators(.hidden)
        .scrollPosition(id:$section,anchor:.top)
        .overlay {
            GeometryReader { full in
                let gutter=full.size.width-geo.size.width
                if gutter>=58 && geo.size.height>460 && !typeSize.isAccessibilitySize {
                    rail.position(x:geo.size.width+gutter/2,y:geo.size.height*0.63)
                }
            }.ignoresSafeArea(.container,edges:.trailing)
        }
    }
    private var rail:some View {
        let symbols=["sun.horizon.fill","road.lanes","fan.fill","chart.line.uptrend.xyaxis"]
        let titles=["暖车","续航","空调","监测"]
        return VStack(spacing:3) {
            ForEach(titles.indices,id:\.self) { index in
                let active=(section ?? 0)==index
                Button {
                    withAnimation(reduceMotion ? nil:.snappy(duration:0.30)) {section=index}
                } label:{
                    VStack(spacing:4) {
                        Image(systemName:symbols[index]).font(.system(size:18,weight:.medium))
                        Text(titles[index]).font(.system(size:11,weight:.medium))
                    }.frame(width:46,height:54).contentShape(Capsule())
                        .background {
                            if active { Capsule().fill(accent.opacity(0.13)).matchedGeometryEffect(id:"current",in:surface) }
                        }
                }.buttonStyle(.plain).foregroundStyle(active ? accent:Color.primary)
                    .accessibilityLabel("跳到"+titles[index]).accessibilityAddTraits(active ? .isSelected:[])
                    .accessibilityIdentifier("commute.jump.\(index)")
            }
        }.padding(4).commutePill()
    }

    private func row<L:View,R:View>(@ViewBuilder left:()->L,@ViewBuilder right:()->R) -> some View {
        HStack(alignment:.top,spacing:0) {
            column(pad:8,content:left)
            column(pad:8,content:right)
        }.padding(.horizontal,6)
    }
    private func column<Content:View>(pad:CGFloat=14,@ViewBuilder content:()->Content)->some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14,content:content)
                .padding(.horizontal,pad).padding(.top,10).padding(.bottom,32)
                .frame(maxWidth:.infinity,alignment:.leading)
        }.scrollIndicators(.hidden)
    }

    private func timeChoice(_ name:String,_ minutes:Int) -> some View {
        Button {
            let stamp=floor(Date().timeIntervalSince1970/60)+Double(minutes)
            departure=minutes==0 ? nil:Date(timeIntervalSince1970:stamp*60)
        } label:{
            Text(name).font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.72)
                .frame(maxWidth:.infinity,minHeight:44)
                .foregroundStyle(minutes==0 && (departure ?? .distantPast)<=Date() ? accent:Color.primary)
                .commutePill()
        }.buttonStyle(.plain).accessibilityIdentifier("commute.after.\(minutes)")
    }

    private func warmup(_ now:Date,_ when:Date,_ outside:Double?,_ advice:WarmupAdvice,dense:Bool=false) -> some View {
        let scheduled=when>now
        let canSet=(advice.start?.timeIntervalSince(now) ?? 0)>1
        let alreadySet=advice.start.map{abs($0.timeIntervalSince(reminder ?? .distantPast))<1} ?? false
        let title:String
        if advice.remoteOn {title="已上报远程空调开启"}
        else if let lead=advice.lead {
            if lead==0 {title="可先不预热"}
            else if canSet,let start=advice.start {title="建议 "+time(start)+" 暖车"}
            else {title=scheduled ? "现在可准备暖车":"建议提前 \(lead) 分钟"}
        } else {title=fetching ? "正在读取气温":"温度待更新"}
        return VStack(alignment:.leading,spacing:dense ? 7:11) {
            HStack {
                Label("出发准备",systemImage:"sun.horizon.fill").font(.headline).foregroundStyle(heat)
                Spacer()
                if dense,scheduled,let lead=advice.lead,lead>0 {
                    Text("提前 \(lead) 分钟").font(.footnote).foregroundStyle(heat)
                }
                if fetching {ProgressView().controlSize(.small)}
                else if outside==nil && !city.isEmpty {
                    Button("重试"){retry+=1}.font(.subheadline)
                }
            }
            Picker("天气城市",selection:Binding(get:{city},set:{name in
                guard city != name else {return}
                Self.cached=nil;weather=nil
                UserDefaults.standard.removeObject(forKey:CommuteNotices.weatherKey)
                city=name
                store.updateCommute()
            })) {
                Text("不联网").tag("")
                ForEach(DuoWeather.cities,id:\.0){entry in Text(entry.0).tag(entry.0)}
            }.pickerStyle(.menu).accessibilityIdentifier("commute.city")
            Text("选城市后仅向 Open-Meteo 查询市中心天气，不含车位或行程。")
                .font(.caption).foregroundStyle(.secondary)
            Text(title).font(.system(.title,design:.rounded,weight:.semibold)).minimumScaleFactor(0.78)
                .accessibilityIdentifier("commute.lead")
            ViewThatFits {
                HStack {conditions(outside,advice)}
                VStack(alignment:.leading,spacing:6){conditions(outside,advice)}
            }.font(.subheadline).monospacedDigit()
            if !dense,scheduled,let lead=advice.lead,lead>0 {
                Text(time(when)+" 出发 · 建议提前 \(lead) 分钟").font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing:6) {
                timeChoice("现在",0)
                timeChoice("10 分后",10)
                timeChoice("30 分后",30)
            }
            DatePicker("出发",selection:Binding(get:{when},set:{departure=$0}),
                       in:now...now.addingTimeInterval(86400),displayedComponents:[.date,.hourAndMinute])
                .font(.subheadline).accessibilityLabel("出发时间").accessibilityIdentifier("commute.departure")
            if canSet,!alreadySet,let start=advice.start {
                Button {
                    Task {await schedule(start:start,leave:when)}
                } label:{
                    Label(((reminder ?? .distantPast)<=now ? "提醒我":"更改提醒")+" · "+time(start),systemImage:"bell.badge")
                        .frame(maxWidth:.infinity,minHeight:34)
                }.buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(busy)
                    .accessibilityIdentifier("commute.remind")
            }
            if let t=reminder,t>now {
                HStack {
                    Text("已设 "+time(t)+" 提醒").font(.footnote)
                    Spacer()
                    Button("取消提醒",role:.destructive) {
                        CommuteNotices.cancel(CommuteNotices.heatID)
                        reminder=nil
                    }.font(.footnote).disabled(busy).accessibilityIdentifier("commute.cancel")
                }
            }
            Text("只提醒，不会自动开启空调。除雾除霜后再出发。")
                .font(.caption).foregroundStyle(.secondary)
        }.commuteCard(heat)
    }
    @ViewBuilder private func conditions(_ outside:Double?,_ advice:WarmupAdvice)->some View {
        if !city.isEmpty {Label(city+" "+(outside.map{num($0)+"°C"} ?? "—"),systemImage:"cloud.sun.fill").foregroundStyle(accent).accessibilityIdentifier("commute.outside")}
        if let cabin=advice.cabin {
            Label("车内 \(num(cabin))°C",systemImage:"car.side").foregroundStyle(heat)
        } else if outside != nil {Text("按出发时预报").foregroundStyle(.secondary)}
        else if !fetching {Text("暂无可用舱温").foregroundStyle(.secondary)}
    }

    private func air(_ advice:WarmupAdvice)->some View {
        let recommended=OwnerClimate(halfDegrees:OwnerClimate.original.halfDegrees,minutes:(advice.lead ?? 0)>5 ? 10:5)!
        let choice=selected ?? recommended
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("远程空调",systemImage:"fan.fill").font(.headline)
                Spacer()
                Button("用推荐值") {custom=recommended}
                    .font(.subheadline).disabled(choice==recommended)
                    .accessibilityIdentifier("commute.recommended")
            }
            ClimateControls(choice:Binding(get:{choice},set:{custom=$0}))
            Text((advice.lead ?? 0)>0 ? "推荐 \(recommended.caption)。运行时长与提前量分开设置。":"可按需手动调整，设置只在本机保存。")
                .font(.caption).foregroundStyle(.secondary)
            CommuteStartButton(store:store,relay:relay,choice:choice)
            Text("使用手机直连时，核对车辆并确认后才提交，实际参数以车端为准。")
                .font(.caption).foregroundStyle(.secondary)
        }.commuteCard()
    }

    private func estimate(_ now:Date,_ mean:Double?,dense:Bool=false) -> some View {
        let scenario=forcedCold ? 5.0:mean
        let ref=store.commuteProfile.reference(temperature:scenario,continued:continued)
        let point=store.latest
        let usable=store.connected && !store.isDemo && store.syncError==nil &&
            store.detailNote==nil && !store.stale && !store.roadSignal
        let amount=ref.estimate(km:trip,soc:usable ? point?.soc:nil,reserve:reserve,capacity:store.capacity)
        return VStack(alignment:.leading,spacing:dense ? 7:10) {
            HStack {
                Label("短途续航",systemImage:"road.lanes").font(.headline)
                Spacer()
                Menu {
                    Button("按所选城市预报"){forcedCold=false}
                    Button("按低温试算"){forcedCold=true}
                } label:{
                    Label(forcedCold ? "低温试算":mean.map{"日均 "+num($0)+"°C"} ?? "综合参考",systemImage:"chevron.down")
                        .font(.caption.weight(.medium))
                }.accessibilityIdentifier("commute.weather")
            }
            Picker("出发场景",selection:$continued) {
                Text("短途日").tag(false)
                Text("较长日").tag(true)
            }.pickerStyle(.segmented).accessibilityIdentifier("commute.mode")
            let layout=typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment:.leading,spacing:8)):AnyLayout(HStackLayout(spacing:8))
            layout {
                Stepper("单程 \(km) km",value:$km,in:1...10)
                    .accessibilityIdentifier("commute.distance")
                Toggle("往返",isOn:$round)
                    .fixedSize(horizontal:!typeSize.isAccessibilitySize,vertical:true)
                    .accessibilityIdentifier("commute.round")
            }.font(.subheadline.weight(.medium))
            if let amount,let rate=ref.rate {
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text(num(amount.energy,2)).font(.system(size:36,weight:.semibold,design:.rounded))
                        .monospacedDigit().foregroundStyle(accent).accessibilityIdentifier("commute.kwh")
                    Text("度").font(.subheadline)
                    Spacer()
                    Text("约用 \(num(amount.drop))%").font(.subheadline.weight(.medium))
                }
                Text("\(num(trip)) km 行驶用电 · \(num(rate)) kWh/100 km")
                    .font(.footnote).foregroundStyle(.secondary)
                if let arrival=amount.arrival,let remaining=amount.remaining {
                    Divider()
                    if let point {
                        Text("上报电量 · "+point.batteryText+" · "+point.at.formatted(date:.omitted,time:.shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent(round ? "返回时预计":"抵达时预计",value:arrival<0 ? "需补能":"\(num(arrival))%")
                        .foregroundStyle(arrival<reserve ? Color.orange:Color.primary)
                    LabeledContent("当前可用 · 留 \(num(reserve))%",value:"约 \(remaining) km")
                    if arrival<reserve {
                        Label("预计低于预留，建议先补能",systemImage:"bolt.trianglebadge.exclamationmark")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                } else {
                    Text("等待近期车辆电量，再估算抵达电量与可用里程。").font(.footnote).foregroundStyle(.secondary)
                }
                DisclosureGroup(isExpanded:$explaining) {
                    if let middle=ref.middle {
                        let lower=num(middle.lowerBound*trip/100,2),upper=num(middle.upperBound*trip/100,2)
                        let span=lower==upper ? lower:lower+"～"+upper
                        Text("历史中间一半的用车日，折算 \(num(trip)) km 约用 \(span) 度。")
                            .font(.subheadline.weight(.medium)).frame(maxWidth:.infinity,alignment:.leading)

                    }
                    Text((continued ? "参考每天观测到超过 20 km、至多 50 km 的用车日。":"参考每天观测到 5～20 km 的用车日。")+"合计 \(num(ref.bucket.km)) km，包含可用的逐日明细或直采片段，无法判断冷启动。按 \(store.capacityText) kWh 折算，出发前预热和停放另计，勿用于长途规划。")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.top,4)
                } label:{
                    Text("\(ref.bucket.count) 个低速用车日 · \(ref.title)").font(.footnote.weight(.medium))
                }.accessibilityIdentifier("commute.basis")
            } else {
                if let rate=store.rate,rate>0,!store.isDemo {
                    Text("综合估算约 "+num(trip/rate*store.capacity/100,2)+" 度").font(.headline)
                    Text("按综合续航折算，尚未针对短途校准。").font(.caption).foregroundStyle(.secondary)
                }
                Text("此场景需要至少 8 个有效日、累计 60 km 的行驶用电。已有 \(ref.bucket.count) 天。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }.commuteCard(accent)
    }

    private func comparison(_ label:String,_ rate:Double,_ scale:Double,_ color:Color)->some View {
        VStack(spacing:5) {
            LabeledContent(label,value:num(rate)+" 度/百公里").font(.subheadline)
            GeometryReader { geo in
                Capsule().fill(color.opacity(0.12)).overlay(alignment:.leading) {
                    Capsule().fill(color).frame(width:geo.size.width*rate/scale)
                }
            }.frame(height:4).accessibilityHidden(true)
        }
    }
    private func monitor(_ now:Date) -> some View {
        let check=store.shortTrips.evaluate(profile:store.comparisonProfile,daily:CommuteNotices.days,now:now)
        let hasBase=store.comparisonProfile.comparisonRate(nil) != nil
        let title=check.high ? "多次短途用电偏高":check.complete ? "近期未见持续偏高":"正在积累短途样本"
        return VStack(alignment:.leading,spacing:10) {
            Label(title,systemImage:check.high ? "exclamationmark.circle":"waveform.path.ecg")
                .font(.headline).foregroundStyle(check.high ? Color.orange:Color.primary)
                .accessibilityIdentifier("commute.status")
            if let observed=check.observed,let baseline=check.normal {
                let scale=max(observed,baseline,1)
                comparison("近期折算",observed,scale,check.high ? heat:accent)
                comparison("个人参考",baseline,scale,.secondary)
                if check.high {
                    Text("停车后先核对冷胎压和供暖设置。若回暖后相似路况仍持续偏高，再请售后检查。")
                        .font(.subheadline)
                }
            } else if !hasBase {
                Text("缺少 14 天前的可比低温记录。可选城市逐步积累日均温。").font(.subheadline)
            } else {
                ProgressView(value:min(1,min(Double(check.count)/4,check.km/20,Double(check.days)/2)))
            }
            Text("近 14 天 · \(check.count) 段 · \(num(check.km)) km · \(check.days) 天")
                .font(.footnote.weight(.medium))
            Text("至少 4 段、20 km、跨 2 天。只统计连续上报并确认已停车的 2～10 km 低速区间。")
                .font(.caption).foregroundStyle(.secondary)
            if store.shortTrips.skipped>0 {
                Text("因断档、行驶状态或读数不足，已略过 \(store.shortTrips.skipped) 段。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("怎样判断偏高") {
                Text("按电量降幅和标称容量折算，与 14 天前的个人低速短途日对照。\(check.matched) 段使用所选城市日均温，缺少匹配时取各温区中最高的可用电耗。累计用电和至少两天的用电都高出 25%，再扣除每段 1 个百分点的读数余量后仍高于参考，才提示。用于筛查，无法判断电池健康。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.top,6)
            }.font(.subheadline)
            Divider()
            Toggle("持续偏高时通知",isOn:Binding(get:{since>0},set:{ on in
                if !on {since=0;CommuteNotices.cancel(CommuteNotices.energyID)}
                else {Task {await enableWatch()}}
            })).disabled(busy || !store.automaticChecks && since==0).accessibilityIdentifier("commute.watch")
            Text("手机直连收到新驻车记录后判断，每天最多一次。后台时间由 iOS 决定。")
                .font(.caption).foregroundStyle(.secondary)
            Link("城市中心天气 · Open-Meteo",destination:URL(string:"https://open-meteo.com/")!)
                .font(.caption)
        }.commuteCard()
    }

    private func pending() async {
        let list=await UNUserNotificationCenter.current().pendingNotificationRequests()
        guard !Task.isCancelled,!busy else {return}
        let req=list.first{$0.identifier==CommuteNotices.heatID}
        reminder=(req?.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()
        if departure==nil,reminder != nil,let stamp=req?.content.userInfo["leave"] as? Double {
            let date=Date(timeIntervalSince1970:stamp)
            if (0...86400).contains(date.timeIntervalSinceNow) {departure=date}
        }
    }
    private func enableWatch() async {
        guard !busy else {return}
        busy=true;defer{busy=false}
        guard await CommuteNotices.allowed() else {
            message="通知权限未开启，请在「设置 → 通知 → 极氪车主手记」中允许通知。";return
        }
        guard store.automaticChecks else {return}
        since=Date().timeIntervalSince1970
    }
    private func schedule(start:Date,leave:Date) async {
        guard !busy else {return}
        busy=true;defer{busy=false}
        guard await CommuteNotices.allowed() else {
            message="未获得通知权限。请在系统设置中允许极氪车主手记发送通知。";return
        }
        let delay=start.timeIntervalSinceNow
        guard delay>=1,leave>start else {message="已到建议时间，请重新选择出发时间。";return}
        let content=UNMutableNotificationContent()
        content.title="出发准备"
        content.body="按你的计划，现在可以检查车窗和暖车需求。空调需自行确认开启。"
        content.userInfo=["leave":leave.timeIntervalSince1970]
        content.sound = .default
        let req=UNNotificationRequest(identifier:CommuteNotices.heatID,content:content,
            trigger:UNTimeIntervalNotificationTrigger(timeInterval:delay,repeats:false))
        do {
            try await UNUserNotificationCenter.current().add(req)
            reminder=start
        } catch {message="本机未能设置提醒，请稍后再试。"}
    }
}

private extension View {
    @ViewBuilder func commutePill() -> some View {
        if #available(iOS 26,*) {
            self.glassEffect(.regular.interactive(),in:Capsule())
        } else {self.background(.regularMaterial,in:Capsule())}
    }
    func commuteCard(_ tint:Color = .clear) -> some View {
        padding(15).frame(maxWidth:.infinity,alignment:.leading)
            .background(LinearGradient(colors:[tint.opacity(0.12),tint.opacity(0.015),tint.opacity(0.065)],
                startPoint:.topTrailing,endPoint:.bottomLeading),in:RoundedRectangle(cornerRadius:24,style:.continuous))
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:24,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:24,style:.continuous).strokeBorder(.white.opacity(0.22),lineWidth:0.7))
    }
}
