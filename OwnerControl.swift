import SwiftUI
import LocalAuthentication

// Native foreground controls have a smaller scope than the Shortcuts catalog.
enum OwnerAction:String,CaseIterable,Identifiable,Sendable {
    case airOn,airOff,lock,unlock,horn,sentryOn,sentryOff
    var sentryTarget:Bool? {
        switch self {case .sentryOn:true;case .sentryOff:false;default:nil}
    }
    var id:String {rawValue}
    var title:String {
        switch self {
        case .airOn: "打开空调"
        case .airOff: "关闭空调"
        case .lock: "上锁"
        case .unlock: "解锁"
        case .horn: "鸣笛寻车"
        case .sentryOn: "开启哨兵模式"
        case .sentryOff: "关闭哨兵模式"
        }
    }
    var symbol:String {
        switch self {
        case .airOn: "fan.fill"
        case .airOff: "fan.slash.fill"
        case .lock: "lock.fill"
        case .unlock: "lock.open.fill"
        case .horn: "speaker.wave.2.fill"
        case .sentryOn: "shield.checkered"
        case .sentryOff: "shield.slash.fill"
        }
    }
    var detail:String {
        switch self {
        case .airOn: "请确认车内人员和周边环境安全。实际温度和时长以车辆为准。"
        case .airOff: "停止远程空调。请确认车内人员和宠物安全。"
        case .lock: "锁上所有车门。请确认人员和钥匙都已离车。"
        case .unlock: "将解锁所有车门及后备箱。请确认本人在车辆旁。"
        case .horn: "车辆会闪灯并鸣笛。请确认附近没有人会受到惊扰。"
        case .sentryOn: "请确认车辆已停妥、停车区域允许使用，开启后可能增加驻车用电。"
        case .sentryOff: "关闭后哨兵将停止驻车监控。请核对车辆，确认要停止防护。"
        }
    }
}

// Distinguish a sentry setting from motion, locks, camera recordings and the command receipt.
struct SentryReading: Equatable {
    enum Phase { case unavailable, missing, conflict, previous, recent, waiting, demo }
    let phase:Phase
    let value:Bool?
    let at:Date?

    static func decode(_ raw:Double?) -> Bool? {
        switch raw {
        case 0: return false
        case 1,2: return true
        default: return nil
        }
    }

    init(raw:Double?,reported:Date?,checked:Date?,now:Date,linked:Bool,conflict:Bool,
         parked:Bool,pending:Date?=nil,demo:Bool=false) {
        guard !demo else {phase = .demo;value=nil;at=nil;return}
        guard linked else {phase = .unavailable;value=nil;at=nil;return}
        guard !conflict else {phase = .conflict;value=nil;at=nil;return}
        guard let reported,let checked,reported<=checked,checked<=now else {
            phase = .missing;value=nil;at=nil;return
        }
        at=reported
        if let pending,reported<=pending {
            phase = .waiting;value=nil;return
        }
        value=Self.decode(raw)
        guard value != nil else {phase = .missing;return}
        phase=parked && now.timeIntervalSince(reported)<900 ? .recent:.previous
    }

    var current:Bool? {phase == .recent ? value:nil}
    var text:String {
        switch phase {
        case .unavailable: "未连接"
        case .missing: "待核实"
        case .conflict: "上报冲突"
        case .previous: value == true ? "上次已开":"上次已关"
        case .recent: value == true ? "已开启":"已关闭"
        case .waiting: "待新上报"
        case .demo: "仅演示"
        }
    }
}

// One stored pair. A confirmation uses a value copy, never a later change to defaults.
struct OwnerClimate: RawRepresentable, Equatable, Sendable {
    static let key="owner.climate.choice.v1"
    static let durations=[5,10,15,20,30]
    static let original=OwnerClimate(halfDegrees:44,minutes:15)!
    static var saved:OwnerClimate {
        UserDefaults.standard.string(forKey:key).flatMap(Self.init(rawValue:)) ?? original
    }
    let halfDegrees:Int
    let minutes:Int
    init?(halfDegrees:Int,minutes:Int){
        guard (32...56).contains(halfDegrees), Self.durations.contains(minutes) else {return nil}
        self.halfDegrees=halfDegrees
        self.minutes=minutes
    }
    init?(rawValue:String){
        let parts=rawValue.split(separator:"/",omittingEmptySubsequences:false)
        guard parts.count==2,let h=Int(parts[0]),let m=Int(parts[1]) else {return nil}
        self.init(halfDegrees:h,minutes:m)
    }
    var rawValue:String {"\(halfDegrees)/\(minutes)"}
    var temperature:Double {Double(halfDegrees)/2}
    var degrees:String {String(halfDegrees/2)+(halfDegrees%2==1 ? ".5":"")+"°C"}
    var caption:String {"\(degrees) · \(minutes) 分钟"}
}

enum OwnerIssue:Error,LocalizedError {
    case connect,expired,stale,park,doors,lock,conflict,retry
    case sentryMissing,sentryUnchanged
    var errorDescription:String? {
        switch self {
        case .connect: "请在「更多 → 自动同步 → 手机直连」连接已获授权的副账号，再回到这里。"
        case .expired: "核对已失效或车辆发生变化，请重新核对。"
        case .stale: "车辆上报已超过 15 分钟。需等待新的停车上报，反复刷新不会唤醒车辆。"
        case .park: "未确认 P 挡和零车速。请停妥并等候新上报。"
        case .doors: "未确认四门及尾门全部关闭，请在车旁检查。"
        case .lock: "当前锁止信号不足以确认已锁，请在车旁核对。"
        case .conflict: "同一时刻的车况存在冲突，请等候新上报。"
        case .retry: "尚未取得近期云端车况，请稍后重新核对。"
        case .sentryMissing: "本次上报无法确认哨兵开关，请在极氪 App 核实。未发送指令。"
        case .sentryUnchanged: "上报状态已经与目标一致，无需重复操作。未发送指令。"
        }
    }
}

struct OwnerReview:Identifiable,Sendable {
    let id=UUID()
    let action:OwnerAction
    private(set) var climate:OwnerClimate?
    let binding:UUID
    private let vehicleLabel:String
    let suffix:String
    let report:Date
    let reportedState:String?
    let expires:Date
    let revision:Int

    init(_ action:OwnerAction,state:PhoneState,revision:Int,now:Date) throws {
        guard let sample=state.queue.last,!state.needsLogin else {throw OwnerIssue.connect}
        guard state.lastFailure==nil,state.retryAfter<=now,
              (0...45).contains(now.timeIntervalSince(sample.point.checked)) else {throw OwnerIssue.retry}
        guard sample.at<=sample.checked,(0...900).contains(now.timeIntervalSince(sample.point.at)) else {throw OwnerIssue.stale}
        guard let merged=sample.signals,!merged.isEmpty,sample.climateConflict != true,
              sample.tyreConflict != true else {throw OwnerIssue.conflict}
        guard let s=state.safetyFields,s.allSatisfy({merged[$0.key]==$0.value}) else {throw OwnerIssue.park}
        guard s["gearAutoStatus"]==0,s["speed"]==0 else {throw OwnerIssue.park}
        let doors=["Driver","Passenger","DriverRear","PassengerRear"]
        if action == .lock || action == .unlock {
            guard s["trunkOpenStatus"]==0,doors.allSatisfy({s["doorOpenStatus"+$0]==0}) else {throw OwnerIssue.doors}
        }
        if action == .unlock {
            guard s["centralLockingStatus"]==2,
                  doors.allSatisfy({s["doorLockStatus"+$0]==1}) else {throw OwnerIssue.lock}
        }
        switch action {
        case .lock,.unlock:
            let locks=doors.map{s["doorLockStatus"+$0]}
            let locked=s["centralLockingStatus"]==2 && locks.allSatisfy{$0==1}
            let unlocked=s["centralLockingStatus"]==0 && locks.allSatisfy{$0==0}
            reportedState=locked ? "已锁":unlocked ? "未锁":nil
        case .airOn,.airOff:
            reportedState=sample.remoteClimate.map{$0 ? "远程空调开":"远程空调关"}
        case .sentryOn,.sentryOff:
            guard let raw=s["vstdModeStatus"],let on=SentryReading.decode(raw) else {throw OwnerIssue.sentryMissing}
            guard on != action.sentryTarget else {throw OwnerIssue.sentryUnchanged}
            reportedState=on ? "哨兵已开启":"哨兵已关闭"
        case .horn:reportedState=nil
        }
        self.action=action
        climate=action == .airOn ? .original:nil
        binding=state.binding
        vehicleLabel=state.label
        suffix=String(state.vin.suffix(6))
        report=sample.point.at
        expires=min(sample.point.checked.addingTimeInterval(45),report.addingTimeInterval(900))
        self.revision=revision
    }

    func choosing(_ choice:OwnerClimate) -> Self {
        var value=self
        if action == .airOn { value.climate=choice }
        return value
    }

    func check(_ state:PhoneState,now:Date) throws {
        guard state.binding==binding,state.label==vehicleLabel,now<expires,state.queue.last?.point.at==report else {throw OwnerIssue.expired}
        _=try OwnerReview(action,state:state,revision:revision,now:now)
    }
}

enum OwnerOutcome:Equatable {
    case verifying,sending,pending,done,denied,rejected,unknown,limited,cancelled,notSent(String)
    var busy:Bool {self == .verifying || self == .sending || self == .pending}
    var title:String {
        switch self {
        case .verifying: "正在核对车控请求"
        case .sending: "正在提交"
        case .pending: "已受理，等待执行回执"
        case .done: "服务回执显示完成"
        case .denied: "服务拒绝了请求"
        case .rejected: "执行回执为拒绝"
        case .unknown: "结果未确认"
        case .limited: "服务限频，结果待核对"
        case .cancelled: "验证未完成，未发送"
        case .notSent: "未发送"
        }
    }
}

struct OwnerFlight {
    let review:OwnerReview
    var outcome:OwnerOutcome = .verifying
    var started:Date?
    static let pollWindow:TimeInterval=60
    static let evidenceWindow:TimeInterval=180
    var receiptDeadline:Date? {started?.addingTimeInterval(Self.pollWindow)}

    // A later drive or a manual unlock must not rewrite an earlier result.
    @MainActor func observation(_ store:DriveStore,now:Date)->(text:String,matches:Bool?) {
        guard let started,outcome == .done,review.action != .horn else {return ("",nil)}
        guard (0...Self.evidenceWindow).contains(now.timeIntervalSince(started)) else {
            return ("本次核对已结束，当前状态请看车况中心。",nil)
        }
        guard review.revision==store.revision,store.automaticChecks,store.syncError==nil,
              store.detailNote==nil,let frame=store.matchedFrame,
              frame.at>max(started,review.report),frame.at<=frame.checked,frame.checked<=now
        else {return ("尚无可核对的新上报。",nil)}
        guard frame["speed"]==0,frame["gearAutoStatus"]==0 else {
            return ("新上报未确认车辆仍在 P 挡静止，请核对车辆。",nil)
        }
        let stamp=frame.at.formatted(date:.omitted,time:.standard)
        switch review.action {
        case .lock,.unlock:
            guard let locked=DuoSignals(store:store,now:now).locked else {
                return ("门锁信号待核实，请在车旁确认。",nil)
            }
            return (stamp+(locked ? " 上报已锁":" 上报未锁"),locked == (review.action == .lock))
        case .airOn,.airOff:
            guard let climate=store.remoteClimate,climate.at==frame.at else {return ("新上报未提供远程空调开关状态。",nil)}
            return (stamp+(climate.on ? " 上报远程空调已开":" 上报远程空调已关"),climate.on == (review.action == .airOn))
        case .sentryOn,.sentryOff:
            guard let on=SentryReading.decode(store.sentryCode) else {
                return ("新上报未确认哨兵状态，请在极氪 App 核对。",nil)
            }
            return (stamp+(on ? " 上报哨兵已开启":" 上报哨兵已关闭"),on==review.action.sentryTarget)
        case .horn:return ("",nil)
        }
    }
    @MainActor func detail(_ store:DriveStore,now:Date)->String {
        switch outcome {
        case .notSent(let reason): return reason
        case .cancelled: return "请重新选择操作，再验证身份。"
        case .sending,.verifying: return "请保持 App 在前台。"
        case .pending:
            if let until=receiptDeadline {
                let left=min(Int(Self.pollWindow),Int(ceil(until.timeIntervalSince(now))))
                if left<=0 {return "回执等待已结束，请核对车辆。"}
                return "只查回执，最多再等 \(left) 秒。"
            }
            return "只查询本次回执，不会重复发送。"
        case .denied: return "请核对极氪分享权限和登录状态。不会切换账号或重发。"
        case .rejected: return "请检查车辆状态和分享权限。未重发。"
        case .unknown,.limited: return "指令可能已经生效。请在车旁或极氪 App 核对，未重发。"
        case .done: break
        }
        if review.action == .horn {return "实际鸣笛和闪灯请以现场为准。"}
        let reading=observation(store,now:now)
        return reading.text+(reading.matches == false ? "，与请求不符，请核对":"")
    }
}

struct OwnerControlSheet:View {
    let action:OwnerAction
    @ObservedObject var relay:ControlRelay
    @ObservedObject var store:DriveStore
    @Environment(\.dismiss) private var dismiss
    @State private var review:OwnerReview?
    @State private var error:String?
    @State private var attempt=0
    @State private var submitted=false
    @State private var activeTask:Task<Void,Never>?
    @State private var showsTouchID=false
    @State private var showingVehicle=false
    @State private var choice:OwnerClimate
    init(action:OwnerAction,relay:ControlRelay,store:DriveStore,climate:OwnerClimate?=nil) {
        self.action=action
        self.relay=relay
        self.store=store
        _choice=State(initialValue:climate ?? .saved)
    }
    @Environment(\.dynamicTypeSize) private var typeSize

    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    VStack(alignment:.leading,spacing:6) {
                        Text(action.title).font(.title.bold()).accessibilityAddTraits(.isHeader)
                        if !submitted,error==nil {
                            Text(action.detail).font(.callout).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                    if submitted {
                        if let sent=review?.climate {Text("已选 "+sent.caption).font(.headline)}
                        receipt
                    } else if let error {
                        unavailable(error)
                    } else if let review {
                        confirmation(review)
                    } else {
                        ProgressView("正在核对车辆与停车状态").padding()
                    }
                }.frame(maxWidth:460,alignment:.leading).frame(maxWidth:.infinity)
                    .padding(.horizontal,20).padding(.vertical,12)
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(Color(uiColor:.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("App 内车控 · 试用").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction){
                    Button {dismiss()} label:{
                        Text(submitted ? (relay.opening ? "收起":"完成"):"取消").foregroundStyle(.primary)
                    }
                        .disabled(submitted && relay.owner?.outcome == .verifying)
                        .accessibilityIdentifier("owner.close")
                }
            }
        }
        .presentationDetents(typeSize >= .xLarge || action == .airOn ? [.large]:[.height(444),.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(uiColor:.systemGroupedBackground))
        .interactiveDismissDisabled(submitted && relay.owner?.outcome == .verifying)
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.didEnterBackgroundNotification)){_ in
            cancelPending()
            if !submitted {relay.interruptReview();review=nil;dismiss()}
        }
        .onDisappear {cancelPending()}
        .fullScreenCover(isPresented:$showingVehicle){VehicleCenter(store:store)}
        .task(id:attempt) {
            error=nil;review=nil
            do {
                let verified=try await store.reviewControl(action)
                guard !Task.isCancelled,self.error==nil else {return}
                if relay.requiresVerification {
                    let device=LAContext()
                    showsTouchID=device.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil) &&
                        device.biometryType == .touchID
                    device.invalidate()
                }
                review=verified
            } catch {
                if !Task.isCancelled {self.error=error.localizedDescription}
            }
        }
    }

    private func cancelPending(){
        guard submitted,relay.owner?.started==nil else {return}
        activeTask?.cancel()
        relay.stopAuthentication()
    }

    private func reviewRow(_ title:String,_ value:String)->some View {
        let layout=typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:3)):AnyLayout(HStackLayout(spacing:10))
        return layout {
            Text(title).foregroundStyle(.secondary)
            if !typeSize.isAccessibilitySize {Spacer(minLength:0)}
            Text(value).fontWeight(.semibold).layoutPriority(1)
        }.frame(maxWidth:.infinity,alignment:.leading)
            .fixedSize(horizontal:false,vertical:true).accessibilityElement(children:.combine)
    }

    @ViewBuilder private func confirmation(_ review:OwnerReview)->some View {
        VStack(spacing:10) {
            reviewRow(store.vehicle.model+" · 车架号末六位",review.suffix).privacySensitive()
            Divider()
            reviewRow("上报时 P 挡 · 静止",review.report.formatted(date:.omitted,time:.standard))
            if let state=review.reportedState {
                Divider()
                reviewRow("上报状态",state)
            }
        }.font(.subheadline).monospacedDigit().padding().background(.background,in:RoundedRectangle(cornerRadius:20))
        if action == .airOn {
            ClimateControls(choice:$choice)
        }
        Text("非官方直连。请核对车架号，确认车辆已停妥且账号有权限。")
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        TimelineView(.periodic(from:.now,by:1)) { tick in
            let left=max(0,Int(ceil(review.expires.timeIntervalSince(tick.date))))
            let changed=store.revision != review.revision || store.matchedFrame?.at != review.report ||
                !store.automaticChecks || store.syncError != nil || store.detailNote != nil || store.roadSignal
            if left==0 || changed {
                Button(left==0 ? "确认已过期 · 重新核对":"车况有变化 · 重新核对") {attempt+=1}
                    .buttonStyle(.bordered).accessibilityIdentifier("owner.recheck")
            } else {
                VStack(spacing:10) {
                    Label("请在 \(left) 秒内确认"+(relay.requiresVerification ? "":" · 未开启身份验证"),systemImage:"timer")
                        .font(.footnote.weight(.medium)).monospacedDigit().fixedSize(horizontal:false,vertical:true).foregroundStyle(left<=10 ? Color.orange:.secondary)
                        .accessibilityIdentifier("owner.validity")
                    Button {
                        guard !submitted,!relay.opening else {return}
                        let confirmed=review.choosing(choice)
                        self.review=confirmed
                        submitted=true
                        activeTask=Task {await relay.executeOwner(confirmed,store:store)}
                    } label:{
                        Label(relay.requiresVerification ? (showsTouchID ? "用触控 ID 确认"+action.title:"确认"+action.title+"并验证身份"):"确认"+action.title,
                              systemImage:relay.requiresVerification ? (showsTouchID ? "touchid":"lock.shield.fill"):action.symbol)
                            .font(.headline).multilineTextAlignment(.center)
                            .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,minHeight:36)
                    }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                        .tint(action == .unlock ? .red:Color.accentColor)
                        .accessibilityIdentifier("owner.confirm")
                }
            }
        }
    }

    @ViewBuilder private func unavailable(_ error:String)->some View {
        Label(error,systemImage:"exclamationmark.circle").font(.callout)
            .frame(maxWidth:.infinity,alignment:.leading)
        if store.phoneLinked,let last=store.latest {
            VStack(spacing:10) {
                LabeledContent("车辆上报",value:last.at.formatted(date:.abbreviated,time:.shortened))
                if let checked=store.phoneChecked {
                    Divider()
                    LabeledContent("查询成功",value:checked.formatted(date:.abbreviated,time:.shortened))
                }
            }.font(.subheadline).padding().background(.background,in:RoundedRectangle(cornerRadius:20))
        }
        if store.automaticChecks {
            TimelineView(.periodic(from:.now,by:1)) {tick in
                if let date=store.phoneRetryAt,date>tick.date {
                    Label("可重新核对时间 "+date.formatted(date:Calendar.current.isDateInToday(date) ? .omitted:.abbreviated,time:.standard),systemImage:"clock").font(.subheadline)
                } else {
                    Button("重新核对车况"){attempt+=1}.buttonStyle(.bordered).accessibilityIdentifier("owner.recheck")
                }
            }
        }
    }

    @ViewBuilder private var receipt:some View {
        if let flight=relay.owner,flight.review.id==review?.id {
            if flight.outcome.busy {ProgressView()}
            TimelineView(.periodic(from:.now,by:flight.outcome.busy ? 1:5)) {tick in
                let mismatch=flight.observation(store,now:tick.date).matches == false
                Text(mismatch ? "车况与请求不符":flight.outcome.title)
                    .font(.title3.weight(.semibold)).foregroundStyle(mismatch ? Color.orange:.primary)
                    .accessibilityIdentifier("owner.outcome")
                VStack(alignment:.leading,spacing:12) {
                    if let time=flight.started {
                        LabeledContent("提交时间",value:time.formatted(date:.omitted,time:.standard)).monospacedDigit()
                        Divider()
                    }
                    if mismatch {
                        LabeledContent("服务回执",value:"显示完成")
                    }
                    if flight.outcome == .done,action != .horn {
                        Label("车端上报",systemImage:"car.side").font(.subheadline.weight(.medium))
                    }
                    Text(flight.detail(store,now:tick.date))
                        .foregroundStyle(mismatch ? Color.orange:.primary)
                        .fixedSize(horizontal:false,vertical:true)
                    if let deadline=store.phoneRetryAt,deadline>tick.date {
                        Text("暂停查询至 "+deadline.formatted(date:Calendar.current.isDateInToday(deadline) ? .omitted:.abbreviated,time:.standard))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }.font(.callout).frame(maxWidth:.infinity,alignment:.leading)
                    .padding().background(.background,in:RoundedRectangle(cornerRadius:20))
            }
            if !relay.opening,flight.started != nil,action != .horn {
                Button {showingVehicle=true} label:{
                    Label("查看车况中心",systemImage:"car.side").frame(minHeight:36)
                }.buttonStyle(.bordered).buttonBorderShape(.capsule).accessibilityIdentifier("owner.inspect")
            }
        } else { Text("已停止本次操作，请核对当前车辆。").font(.callout) }
    }
}

struct OwnerVehicleCard:View {
    @ObservedObject var store:DriveStore
    let wide:Bool
    let inspect:()->Void
    @AppStorage("garage.background") private var background=""
    @AppStorage("garage.pose") private var pose=0
    @Environment(\.colorScheme) private var scheme
    @EnvironmentObject private var weather:DuoWeather

    private func picture(_ signals:DuoSignals,now:Date)->some View {
        GeometryReader {g in
            if let photo=store.photo,background=="photo" || background.isEmpty {
                Image(uiImage:photo).resizable().scaledToFill().frame(width:g.size.width,height:g.size.height).clipped()
            } else if store.vehicle.model != "001" {
                Image(systemName:"car.side.fill").resizable().scaledToFit().padding(18)
                    .frame(width:g.size.width,height:g.size.height).foregroundStyle(.secondary)
                    .background(Color(uiColor:.secondarySystemGroupedBackground))
                    .accessibilityHidden(true)
            } else {
                let scene=background=="weather" ? weather.scene(at:now):GaragePlace.resolved(background,dark:scheme == .dark)
                GarageStage(angle:pose,place:scene,size:g.size,immersive:false,signals:signals,
                    layout:.init(center:g.size.width/2,floor:g.size.height*0.84,width:g.size.width*(wide ? 0.7:0.81)))
            }
        }.frame(height:wide ? 208:88).clipShape(RoundedRectangle(cornerRadius:wide ? 20:15))
    }

    var body:some View {
        TimelineView(.periodic(from:.now,by:10)) { tick in
            let s=DuoSignals(store:store,now:tick.date)
            let lock=s.locked.map{$0 ? "已锁":"未锁"} ?? (s.lockInferred ? "推测已锁":"待核对")
            let cabin=s.cabin.map{String(format:"%.1f°C",$0)} ?? "未提供"
            Button(action:inspect) {
                VStack(alignment:.leading,spacing:12) {
                    if wide {picture(s,now:tick.date)}
                    HStack(spacing:12) {
                        if !wide {picture(s,now:tick.date).frame(maxWidth:118)}
                        VStack(alignment:.leading,spacing:7) {
                            HStack {
                                Text(store.vehicle.model).font(.headline).tracking(0.8)
                                Spacer()
                                Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                            }
                            Text(store.syncHint).font(.caption).foregroundStyle(.secondary)
                            ViewThatFits(in:.horizontal) {
                                HStack(spacing:14) {
                                    Label(lock,systemImage:s.locked == false ? "lock.open":"lock")
                                    Label(cabin,systemImage:"thermometer.medium")
                                }.fixedSize()
                                Text("车锁"+lock+" · 舱温"+cabin)
                            }.font(.subheadline.weight(.medium))
                        }
                    }.padding(.horizontal,wide ? 4:0).padding(.bottom,wide ? 4:0)
                }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
                    .background(.background,in:RoundedRectangle(cornerRadius:26))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("查看车况中心").accessibilityIdentifier("owner.car")
        }
    }
}

struct ClimateControls:View {
    @Binding var choice:OwnerClimate
    @AppStorage(OwnerClimate.key) private var saved=OwnerClimate.original.rawValue
    var body:some View {
        VStack(spacing:12) {
            HStack {
                temperatureStep(-1)
                Spacer()
                Text(choice.degrees).font(.system(.title,design:.rounded,weight:.semibold))
                    .monospacedDigit().minimumScaleFactor(0.72).lineLimit(1)
                    .accessibilityIdentifier("climate.degrees")
                Spacer()
                temperatureStep(1)
            }
            Picker("运行时长",selection:Binding(get:{choice.minutes},set:{ value in
                if let next=OwnerClimate(halfDegrees:choice.halfDegrees,minutes:value){choice=next}
            })) {
                ForEach(OwnerClimate.durations,id:\.self){minute in Text("\(minute) 分").tag(minute)}
            }.pickerStyle(.segmented).accessibilityIdentifier("climate.duration")
            Button {
                saved=choice.rawValue
            } label:{
                let same=saved == choice.rawValue
                Label(same ? "当前常用设置":"设为常用 · "+choice.caption,systemImage:same ? "checkmark.circle":"star")
                    .font(.footnote.weight(.medium)).frame(maxWidth:.infinity,minHeight:36)
            }.disabled(saved==choice.rawValue).accessibilityIdentifier("climate.save")
        }.padding(.horizontal,14).padding(.vertical,10)
            .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:20))
    }
    private func temperatureStep(_ amount:Int) -> some View {
        let next=OwnerClimate(halfDegrees:choice.halfDegrees+amount,minutes:choice.minutes)
        return Button {
            if let next {choice=next}
        } label:{
            Image(systemName:amount>0 ? "plus":"minus").font(.title3.weight(.semibold))
                .frame(width:44,height:44).background(.background,in:Circle()).contentShape(Circle())
        }.disabled(next==nil).accessibilityLabel(amount>0 ? "升高半度":"降低半度")
            .accessibilityIdentifier(amount>0 ? "climate.up":"climate.down")
    }
}
