import SwiftUI
import UIKit
import LocalAuthentication

// The native UI is the only source of a request. Neither vehicle snapshots,
// the embedded tools, nor incoming URLs can select or run a shortcut.
enum CabinSeat: String, CaseIterable, Identifiable {
    case driver = "主驾", passenger = "副驾", left = "二排左", right = "二排右"
    var id: String { rawValue }
}

enum CarAction: Hashable, Identifiable {
    case lock, unlock, flash, horn
    case status, airOn, airOff, wheelOn, wheelOff, sentryOn, sentryOff, chargeStart, chargeStop
    case heat(CabinSeat), ventilate(CabinSeat), heatOff, fanOff

    static var all: [Self] {
        [.status, .lock, .unlock, .flash, .horn, .airOn, .airOff, .wheelOn, .wheelOff] +
        CabinSeat.allCases.flatMap { [Self.heat($0), .ventilate($0)] } +
        [.heatOff, .fanOff, .sentryOn, .sentryOff, .chargeStart, .chargeStop]
    }

    // Each entry names exactly one user-created shortcut, with fixed parameters.
    var spec: (id: String, label: String, official: String, option: String?) {
        switch self {
        case .lock: ("lock", "车辆上锁", "车辆解锁/上锁", "上锁")
        case .unlock: ("unlock", "车辆解锁", "车辆解锁/上锁", "解锁")
        case .flash: ("flash", "闪灯寻车", "车辆闪灯/闪灯鸣笛", "闪灯")
        case .horn: ("horn", "闪灯鸣笛寻车", "车辆闪灯/闪灯鸣笛", "闪灯鸣笛")
        case .status: ("status", "查看车辆状态", "查看车辆状态", nil)
        case .airOn: ("airOn", "打开空调", "打开/关闭空调", "打开")
        case .airOff: ("airOff", "关闭空调", "打开/关闭空调", "关闭")
        case .wheelOn: ("wheelOn", "打开方向盘加热", "打开/关闭方向盘加热", "打开")
        case .wheelOff: ("wheelOff", "关闭方向盘加热", "打开/关闭方向盘加热", "关闭")
        case .sentryOn: ("sentryOn", "打开哨兵模式", "打开/关闭哨兵模式", "打开")
        case .sentryOff: ("sentryOff", "关闭哨兵模式", "打开/关闭哨兵模式", "关闭")
        case .chargeStart: ("chargeStart", "开始充电", "开始/停止充电", "开始")
        case .chargeStop: ("chargeStop", "停止充电", "开始/停止充电", "停止")
        case .heat(let seat): ("heat." + seat.rawValue, "打开" + seat.rawValue + "座椅加热", "打开座椅加热", seat.rawValue)
        case .ventilate(let seat): ("vent." + seat.rawValue, "打开" + seat.rawValue + "座椅通风", "打开座椅通风", seat.rawValue)
        case .heatOff: ("heatOff", "关闭座椅加热", "关闭座椅加热/通风", "加热")
        case .fanOff: ("fanOff", "关闭座椅通风", "关闭座椅加热/通风", "通风")
        }
    }

    var id: String { spec.id }
    var label: String { spec.label }
    var shortcut: String {
        // Existing v1 associations must never be silently pointed at a different shortcut.
        let legacy=UserDefaults.standard.stringArray(forKey:"owner.manualActions.v1") ?? []
        return (legacy.contains(id) ? "001 · " : "极氪车主手记 · ") + label
    }
    var note: String {
        switch self {
        case .lock: "请先确认车内人员安全。完成后请在极氪 App 核实门锁。"
        case .unlock: "将解除车辆门锁。请在车辆附近、确认停妥时使用，随后需通过手机身份验证。"
        case .flash: "仅闪灯，不鸣笛。请确认车辆已停妥。"
        case .horn: "将闪灯并鸣笛，请确认车辆停妥且环境允许。"
        case .chargeStart: "请先确认充电枪已连接、充电条件及费用。"
        case .chargeStop: "可能中断正在进行的充电，并影响出发电量。"
        case .sentryOff: "关闭后，车辆将不再通过哨兵模式监控周边。"
        case .sentryOn: "请留意停车环境和额外耗电。"
        case .heatOff, .fanOff: "此动作不区分座位，关闭范围由车辆决定。"
        case .heat, .wheelOn: "请确认相关座位适合加热。"
        case .status: "仅交给官方动作查看，不会把结果导入「极氪车主手记」。"
        default: "请在停车时使用，并核对车辆和车内人员情况。"
        }
    }

    var parkedOnly:Bool {
        switch self {case .lock,.unlock,.flash,.horn,.sentryOn,.sentryOff:true;default:false}
    }
    @MainActor func blocked(in store:DriveStore)->Bool {
        guard parkedOnly, !store.isDemo, let snapshot=store.synced,
              let last=snapshot.readings.last,(0...900).contains(Date().timeIntervalSince(last.at)),
              let fields=snapshot.signals else {return false}
        return fields.isEmpty || (fields["speed"] ?? 0)>0 || fields["gearAutoStatus"]==1 || fields["gearAutoStatus"]==3
    }
    var hint:String {"需要确认，随后打开快捷指令"}
    var editorURL: URL? {
        var parts=URLComponents()
        parts.scheme="shortcuts"
        parts.host="open-shortcut"
        parts.queryItems=[URLQueryItem(name:"name",value:shortcut)]
        return parts.url
    }
}

// The callback only describes the shortcut. Never use its output as vehicle data.
struct ShortcutRun {
    enum Outcome:String,CaseIterable {case success,cancel,error}
    let id=UUID()
    let action:CarAction
    let started:Date
    let previous:Date?
    let vehicle:String?
    private(set) var outcome:Outcome?
    var request:URL? {
        var url=URLComponents()
        url.scheme="shortcuts"
        url.host="x-callback-url"
        url.path="/run-shortcut"
        url.queryItems=[URLQueryItem(name:"name",value:action.shortcut)] + Outcome.allCases.map {
            URLQueryItem(name:"x-"+$0.rawValue,value:"xingzhi001owner://control-return/"+id.uuidString+"/"+$0.rawValue)
        }
        return url.url
    }
    mutating func accept(_ url:URL,now:Date) -> Bool {
        guard waiting(at:now),
              url.absoluteString.utf8.count<=16000, let parts=URLComponents(url:url,resolvingAgainstBaseURL:false),
              parts.scheme=="xingzhi001owner", parts.host=="control-return", parts.user==nil,parts.password==nil,
              parts.port==nil,parts.fragment==nil,
              let event=Outcome.allCases.first(where:{parts.percentEncodedPath=="/"+id.uuidString+"/"+$0.rawValue})
        else {return false}
        if let fields=parts.queryItems {
            let allowed=event == .success ? "result" : "errorMessage"
            guard event != .cancel, fields.count==1,fields[0].name==allowed else {return false}
        }
        outcome=event
        return true
    }
    func waiting(at date:Date)->Bool {
        outcome==nil && (0...90).contains(date.timeIntervalSince(started))
    }
    var canCheck:Bool {
        switch action {case .lock,.unlock,.chargeStart,.chargeStop,.airOn,.airOff,.sentryOn,.sentryOff:true;default:false}
    }
    // Bound active readbacks even when the app repeatedly returns to foreground.
    static let readOffsets:[TimeInterval]=[0,12,32]
    // Later regular refreshes may still report a change.
    func inWindow(_ date:Date)->Bool {(0...900).contains(date.timeIntervalSince(started))}
}

// Only actions manually checked on this device can be prepared or confirmed.
struct ControlConsent {
    var known: Set<String>
    private(set) var pending: CarAction?
    private(set) var preparedAt: TimeInterval = 0
    private var lastRequest: TimeInterval?

    init(names: [String]) {
        known=Set(names).intersection(CarAction.all.map(\.id))
    }
    mutating func prepare(_ action: CarAction, at time: TimeInterval, isDemo:Bool) -> Bool {
        pending=nil
        guard !isDemo, known.contains(action.id), !cooling(at:time) else {return false}
        pending=action
        preparedAt=time
        return true
    }
    func cooling(at time:TimeInterval)->Bool {
        guard let lastRequest else {return false}
        return time-lastRequest < 10
    }
    mutating func cancel(){ pending=nil }
    mutating func confirm(_ action: CarAction, at time: TimeInterval, foreground:Bool, isDemo:Bool) -> Bool {
        defer{pending=nil}
        guard !isDemo, foreground, pending==action, known.contains(action.id),
              (0...45).contains(time-preparedAt), !cooling(at:time) else {return false}
        lastRequest=time
        return true
    }
}

// Editing a home position only changes its label and target, never the shortcut consent.
struct HomeActions {
    static let initial:[CarAction] = [.airOn,.airOff,.lock,.unlock,.horn]
    private(set) var actions:[CarAction]
    init(ids:[String]) {
        let restored=ids.compactMap { id in CarAction.all.first{$0.id==id} }
        actions = ids.count==Self.initial.count && Set(restored).count==Self.initial.count ? restored:Self.initial
    }
    mutating func replace(_ index:Int,with action:CarAction) {
        guard actions.indices.contains(index) else {return}
        if let old=actions.firstIndex(of:action) {actions.swapAt(index,old)}
        else {actions[index]=action}
    }
}

private extension CarAction {
    var compactLabel:String {
        switch self {
        case .lock:"上锁"
        case .unlock:"解锁"
        case .flash:"闪灯寻车"
        case .horn:"鸣笛寻车"
        case .status:"查车况"
        case .airOn:"开空调"
        case .airOff:"关空调"
        case .wheelOn:"方向盘加热"
        case .wheelOff:"关方向盘加热"
        case .sentryOn:"开哨兵"
        case .sentryOff:"关哨兵"
        case .chargeStart:"开始充电"
        case .chargeStop:"停止充电"
        case .heat(let seat):seat.rawValue+"加热"
        case .ventilate(let seat):seat.rawValue+"通风"
        case .heatOff:"关座椅加热"
        case .fanOff:"关座椅通风"
        }
    }
    var symbol:String {
        switch self {
        case .lock:"lock.fill"
        case .unlock:"lock.open.fill"
        case .flash:"light.beacon.max"
        case .horn:"speaker.wave.2.fill"
        case .status:"car.side.fill"
        case .airOn:"fan.fill"
        case .airOff:"fan.slash.fill"
        case .wheelOn,.wheelOff:"steeringwheel"
        case .heat,.heatOff:"heat.waves"
        case .ventilate,.fanOff:"wind"
        case .sentryOn,.sentryOff:"shield.lefthalf.filled"
        case .chargeStart:"bolt.fill"
        case .chargeStop:"stop.circle"
        }
    }
}

@MainActor final class ControlRelay:ObservableObject {
    private static let key="owner.manualActions.v2"
    @Published private(set) var consent=ControlConsent(names:UserDefaults.standard.stringArray(forKey:key) ?? UserDefaults.standard.stringArray(forKey:"owner.manualActions.v1") ?? [])
    @Published var result: String?
    @Published private(set) var opening=false
    private var now:TimeInterval { ProcessInfo.processInfo.systemUptime }

    @Published private var run:ShortcutRun?
    private var checking:Task<Void,Never>?
    private var checkCount=0
    @Published private(set) var owner:OwnerFlight?
    private var preview:OwnerAction?
    var hasMessage:Bool {owner != nil || run != nil || result != nil}

    func clearReceipt() {
        checking?.cancel()
        checking=nil;checkCount=0;run=nil;result=nil;owner=nil
    }
    func receiveReturn(_ url:URL,store:DriveStore) {
        guard !store.isDemo,var current=run,current.vehicle==store.synced?.vehicle,
              current.accept(url,now:Date()) else {return}
        UserDefaults.standard.set(current.started.timeIntervalSince1970+10,forKey:Self.delayKey)
        run=current;result=nil
        foreground(store)
    }
    func foreground(_ store:DriveStore) {
        guard let flight=run,flight.outcome == .success,flight.canCheck,flight.inWindow(Date()),
              !store.isDemo,store.connected,let vehicle=flight.vehicle,store.synced?.vehicle==vehicle,
              UIApplication.shared.applicationState == .active,store.phoneLinked else {return}
        beginChecks(store,flight:flight)
    }
    // Only poll the read-only feed. Never repeat a shortcut or infer success from its callback.
    private func beginChecks(_ store:DriveStore,flight:ShortcutRun) {
        guard checking==nil,checkCount<ShortcutRun.readOffsets.count,
              Date().timeIntervalSince(flight.started)<=120 else {return}
        checking=Task { [weak self,weak store] in
            guard let self,let store else {return}
            defer {if self.run?.id==flight.id {self.checking=nil}}
            let base=Date()
            while self.checkCount<ShortcutRun.readOffsets.count {
                let wait=base.addingTimeInterval(ShortcutRun.readOffsets[self.checkCount]).timeIntervalSinceNow
                if wait>0 {do {try await Task.sleep(for:.seconds(wait))}catch{return}}
                guard !Task.isCancelled,self.run?.id==flight.id,store.phoneLinked,store.connected,store.synced?.vehicle==flight.vehicle,
                      UIApplication.shared.applicationState == .active,Date().timeIntervalSince(flight.started)<=120,
                      (store.phoneRetryAt ?? .distantPast)<=Date(),
                      self.observation(in:store,now:Date())?.matched != true else {return}
                self.checkCount+=1
                await store.refreshAfterControl()
            }
        }
    }

    private func observation(in store:DriveStore,now:Date) -> (text:String,matched:Bool?)? {
        guard let run,run.outcome == .success,run.canCheck,run.inWindow(now),
              store.connected,!store.isDemo,store.syncError==nil,
              let id=run.vehicle,store.synced?.vehicle==id,let point=store.synced?.readings.last,
              point.at>run.started,point.at>(run.previous ?? .distantPast),
              point.at<=point.checked,point.checked<=now,now.timeIntervalSince(point.at)<=180 else {return nil}
        let state=DuoSignals(store:store,now:now)
        guard state.statusAt==point.at else {return nil}
        let status:String
        let matched:Bool?
        switch run.action {
        case .lock,.unlock:
            guard !state.lockInferred,let locked=state.locked else {return nil}
            matched=locked == (run.action == .lock)
            status=locked ? "已锁":"未锁"
        case .sentryOn,.sentryOff:
            guard let on=store.sentryReading(at:now).current else {return nil}
            matched=on == (run.action == .sentryOn)
            status=on ? "哨兵已开启":"哨兵已关闭"
        case .airOn,.airOff:
            guard let stamp=store.synced?.signals?["temperatureUpdateTime"],stamp>run.started.timeIntervalSince1970*1000,
                  stamp<=point.checked.timeIntervalSince1970*1000,let cabin=state.cabin else {return nil}
            matched=nil
            status="舱温 "+cabin.formatted(.number.precision(.fractionLength(0...1)))+" °C，空调开关待核实"
        case .chargeStart,.chargeStop:
            guard let plugged=state.plugged else {return nil}
            matched=state.isCharging == (run.action == .chargeStart)
            status=state.isCharging ? "正在充电":(plugged ? "已插枪，未充电":"未连接充电枪")
        default:return nil
        }
        return (point.at.formatted(date:.omitted,time:.standard)+" 车端上报 · "+status,matched)
    }
    func message(in store:DriveStore,now:Date)->String? {
        if let owner {
            let reading=owner.observation(store,now:now)
            if reading.matches == false {return owner.review.action.title+" · 车况与请求不符，"+reading.text}
            return owner.review.action.title+" · "+owner.outcome.title+"　"+owner.detail(store,now:now)
        }
        if let result {return result}
        guard let run else {return nil}
        let name=run.action.compactLabel
        switch run.outcome {
        case .cancel:return name+" · 快捷指令已取消"
        case .error:return name+" · 快捷指令报错，请在极氪核对"
        case nil:
            if let remaining=waitSeconds(now) {return name+" · 已交给快捷指令，等待返回（\(remaining) 秒）"}
            return name+" · 未收到回执，请在极氪核对"
        case .success:
            guard run.canCheck,store.connected,let id=run.vehicle,store.synced?.vehicle==id else {
                return name+" · 快捷指令已返回，车端结果请在极氪核对"
            }
            if let observed=observation(in:store,now:now) {
                return name+" · "+observed.text+(observed.matched == false ? "，与请求不符，请核对":"")
            }
            if !run.inWindow(now) {return name+" · 核对时间已结束，请在极氪核对"}
            if let latest=store.latest,latest.at>run.started,now.timeIntervalSince(latest.at)>180 {
                return name+" · 新上报已超过 3 分钟，请在极氪核对"
            }
            return name+(store.syncError==nil ? " · 快捷指令已返回，等待车辆新上报":" · 同步受阻，车端结果待核对")
        }
    }

    func marked(_ item:CarAction)->Bool {consent.known.contains(item.id)}
    func mark(_ item: CarAction, _ enabled: Bool, store:DriveStore) {
        guard !store.isDemo, !opening else {return}
        if !waiting {clearReceipt()}
        consent.cancel()
        if enabled {consent.known.insert(item.id)}else{consent.known.remove(item.id)}
        UserDefaults.standard.set(consent.known.sorted(),forKey:Self.key)
        if !waiting {result=enabled ? "已关联「"+item.label+"」，尚未运行。" : "已取消关联，系统中的快捷指令保留。"}
    }
    func prepare(_ item:CarAction,store:DriveStore)->Bool {
        guard canDispatch() else {return false}
        if item.blocked(in:store) {
            result="车况有行驶信号或数据冲突，请停妥并更新后再试。";return false
        }
        return consent.prepare(item,at:now,isDemo:store.isDemo)
    }
    func cancel(){consent.cancel()}

    private static let delayKey="controls.waitUntil.v1"
    private var waiting:Bool {run?.waiting(at:Date())==true}

    // An anonymous expiry is enough to block re-entry after a process restart.
    // Never persist the selected action, callback URL, shortcut output or vehicle.
    func holdSeconds(_ date:Date)->Int {
        let remaining=UserDefaults.standard.double(forKey:Self.delayKey)-date.timeIntervalSince1970
        return remaining>0 && remaining<=90 ? Int(ceil(remaining)):0
    }
    func prepareOwner(_ action:OwnerAction)->Bool {
        guard canDispatch() else {return false}
        consent.cancel()
        clearReceipt()
        preview=action
        return true
    }

    func interruptReview() {
        stopAuthentication()
        if let preview,owner==nil {
            result=preview.title+" · 核对已中断，未发送"
        }
        preview=nil
    }

    func endReview() {
        if UIApplication.shared.applicationState == .background {interruptReview()}
        preview=nil
    }
    private func canDispatch()->Bool {
        if opening || waiting {return false}
        if consent.cooling(at:now) || holdSeconds(Date())>0 {
            if run==nil && owner==nil {result="刚刚请求了车控，请先在极氪核对结果。"}
            return false
        }
        return true
    }
    private func dispatch(_ flight:ShortcutRun,to url:URL) {
        run=flight
        let time=Date().timeIntervalSince1970
        UserDefaults.standard.set(time+90,forKey:Self.delayKey)
        UIApplication.shared.open(url,options:[:]) { [weak self] opened in
            guard let self,self.run?.id==flight.id,self.run?.outcome==nil else {return}
            if !opened {
                UserDefaults.standard.set(time+10,forKey:Self.delayKey)
                self.clearReceipt()
                self.result="未打开快捷指令，请检查系统 App 和指令名称。"
            }
        }
    }
    func waitSeconds(_ date:Date)->Int? {
        guard let run,run.waiting(at:date) else {return nil}
        return max(1,Int(ceil(90-date.timeIntervalSince(run.started))))
    }
    private static let verificationKey="controls.verifyOwner.v1"
    @Published private(set) var requiresVerification=UserDefaults.standard.bool(forKey:verificationKey)
    @Published private(set) var verificationNotice:String?
    func setVerification(_ enabled:Bool) {
        let app=UIApplication.shared
        guard enabled != requiresVerification,!opening,preview==nil,
              app.applicationState == .active,app.isProtectedDataAvailable else {return}
        verificationNotice=nil
        if enabled {
            guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication,error:nil) else {
                verificationNotice="无法开启，请先在系统设置中启用设备密码。";return
            }
            UserDefaults.standard.set(true,forKey:Self.verificationKey)
            requiresVerification=true
        } else {
            opening=true
            Task {
                defer {opening=false}
                guard await verifyOwner("关闭后，任何使用这台已解锁手机的人都能确认车控，包括解锁车辆。") else {
                    verificationNotice="未完成验证，车控身份验证仍开启。";return
                }
                UserDefaults.standard.set(false,forKey:Self.verificationKey)
                requiresVerification=false
            }
        }
    }

    private func verifyOwner(_ reason:String) async -> Bool {
        let app=UIApplication.shared
        guard app.applicationState == .active,app.isProtectedDataAvailable else {return false}
        let context=LAContext()
        context.localizedCancelTitle="取消操作"
        authentication=context
        defer {context.invalidate();if authentication===context {authentication=nil}}
        let ok=try? await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:reason)
        guard ok==true,authentication===context else {return false}
        for _ in 0..<12 where app.applicationState == .inactive {
            try? await Task.sleep(for:.milliseconds(100))
        }
        return authentication===context && !Task.isCancelled && app.applicationState == .active && app.isProtectedDataAvailable
    }

    private var authentication:LAContext?
    func stopAuthentication(){authentication?.invalidate();authentication=nil}
    func perform(_ item:CarAction,store:DriveStore) {
        let until=consent.preparedAt+45
        if item.blocked(in:store) {
            cancel();result="车况有行驶信号或数据冲突，停妥并更新后再试。";return
        }
        guard canDispatch() else {cancel();return}
        guard consent.confirm(item,at:now,foreground:UIApplication.shared.applicationState == .active,isDemo:store.isDemo)
        else {result="确认已失效，请重新选择操作。";return}
        #if targetEnvironment(simulator)
        result="模拟器演练完成，没有调用快捷指令。"
        #else
        opening=true
        clearReceipt()
        let vehicle=store.synced?.vehicle
        Task {
            defer {opening=false}
            guard !store.isDemo, UIApplication.shared.applicationState == .active else {
                result="已取消，未运行快捷指令。";return
            }
            if item == .unlock || item == .sentryOn || item == .sentryOff {
                let context=LAContext()
                authentication=context
                defer {authentication=nil; context.invalidate()}
                let ok=try? await context.evaluatePolicy(.deviceOwnerAuthentication,
                    localizedReason:"核验身份后，将运行已关联的「"+item.label+"」快捷指令。")
                guard ok==true,authentication===context else {result="未通过身份验证，未运行快捷指令。";return}
                if UIApplication.shared.applicationState == .inactive {try? await Task.sleep(for:.milliseconds(300))}
                guard authentication===context else {result="验证已取消。";return}
            }
            guard UIApplication.shared.applicationState == .active, now<=until,marked(item),
                  !store.isDemo,!item.blocked(in:store),store.synced?.vehicle==vehicle else {
                result="确认过期或车辆状态变化，未运行快捷指令。";return
            }
            let flight=ShortcutRun(action:item,started:Date(),previous:store.latest?.at,vehicle:vehicle)
            guard let url=flight.request else {result="无法创建快捷指令请求。";return}
            dispatch(flight,to:url)
        }
        #endif
    }
}

private struct ControlRequest {
    var setup:CarAction?
    var selected:CarAction?
    var demoNotice=false
    var native:OwnerAction?
    var vehicle=false
    @MainActor mutating func begin(_ item:CarAction,relay:ControlRelay,store:DriveStore,official:Bool=false) {
        if item == .status && !official {vehicle=true;return}
        guard !store.isDemo else {relay.cancel();demoNotice=true;return}
        if !official,let action=OwnerAction(rawValue:item.id) {
            if relay.prepareOwner(action) {native=action}
            return
        }
        if !relay.marked(item) {setup=item}
        else if relay.prepare(item,store:store) {selected=item}
    }
}

private struct ControlPrompt:ViewModifier {
    @ObservedObject var relay:ControlRelay
    @ObservedObject var store:DriveStore
    @Binding var prompt:ControlRequest
    var climate:OwnerClimate?=nil
    @Environment(\.scenePhase) private var phase

    func body(content:Content)->some View {
        content
            .fullScreenCover(isPresented:$prompt.vehicle) { VehicleCenter(store:store) }
            .sheet(item:$prompt.native,onDismiss:relay.endReview){action in
                OwnerControlSheet(action:action,relay:relay,store:store,climate:climate)
            }
            .sheet(item:$prompt.setup){item in ShortcutSetup(item:item,relay:relay,store:store)}
            .alert("演示模式",isPresented:$prompt.demoNotice) {
                Button("知道了",role:.cancel){}
            } message:{
                Text("这里只预览车控按钮。请连接车辆后再使用直控或关联快捷指令。")
            }
            .alert(prompt.selected.map{$0.label+"？"} ?? "确认操作",isPresented:Binding(get:{prompt.selected != nil},set:{if !$0 {prompt.selected=nil}}),presenting:prompt.selected){item in
                Button("取消",role:.cancel){relay.cancel()}
                Button("检查配置"){relay.cancel();prompt.setup=item}
                Button("已停妥，确认运行",role:[CarAction.sentryOff,.chargeStop,.unlock,.horn].contains(item) ? .destructive:nil){relay.perform(item,store:store)}
                    .disabled(store.isDemo || item.blocked(in:store))
            }message:{item in
                Text("将运行「"+item.shortcut+"」。请核对指令内容和极氪 App 当前所选车辆。请先确认已停妥，车端结果以极氪 App 为准。\n"+item.note)
            }
            .onChange(of:store.isDemo){_,_ in
                prompt=ControlRequest();relay.cancel();relay.stopAuthentication();relay.clearReceipt()
            }
            .onChange(of:phase){_,next in
                if next != .active {prompt.selected=nil;relay.cancel()}
                if next == .background {relay.interruptReview()}
            }
            .onDisappear {relay.stopAuthentication();if prompt.selected != nil {prompt.selected=nil;relay.cancel()}}
    }
}


private struct ControlReceipt:View {
    @ObservedObject var relay:ControlRelay
    @ObservedObject var store:DriveStore
    var body:some View {
        TimelineView(.periodic(from:.now,by:relay.holdSeconds(Date())>0 ? 1:10)) { tick in
            if let message=relay.message(in:store,now:tick.date) {
                let pending=relay.waitSeconds(tick.date) != nil || relay.owner?.outcome.busy==true
                HStack(spacing:8) {
                    Image(systemName:pending ? "hourglass":"info.circle").foregroundStyle(Color.accentColor)
                    VStack(alignment:.leading,spacing:3) {
                        Text(message).font(.footnote)
                        if !pending,relay.holdSeconds(tick.date)>0 {
                            Text("\(relay.holdSeconds(tick.date)) 秒后可再次操作").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    if !pending {
                        Button(action:relay.clearReceipt){Image(systemName:"xmark.circle.fill").frame(width:36,height:36)}
                            .foregroundStyle(.secondary).accessibilityLabel("收起操作提示")
                    }
                }.padding(.leading,5)
            }
        }
    }
}

private extension CarAction {
    var needsHomeShortcut: Bool { self != .status && OwnerAction(rawValue:id) == nil }
}

private struct HomeCluster: Identifiable {
    let first: CarAction
    let second: CarAction?
    var id: String { first.id }

    // Pair neighbours only. Never change the user's ordering or infer an action from a reading.
    static func layout(_ actions: [CarAction]) -> [HomeCluster] {
        var rest = actions[...]
        var result = [HomeCluster]()
        while let first = rest.popFirst() {
            let pair: Bool
            switch (first, rest.first) {
            case (.airOn, .airOff), (.airOff, .airOn), (.lock, .unlock), (.unlock, .lock): pair = true
            default: pair = false
            }
            result.append(HomeCluster(first: first, second: pair ? rest.popFirst() : nil))
        }
        return result
    }
}

private struct HomePress: ButtonStyle {
    var reported=false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(!enabled && !reported ? 0.42 : configuration.isPressed ? 0.58 : 1)
            .scaleEffect(configuration.isPressed && !reduce ? 0.955 : 1)
            .animation(reduce ? nil : .snappy(duration: 0.18), value: configuration.isPressed)
    }
}

private struct ControlSurface: ViewModifier {
    var floating=false
    @Environment(\.accessibilityReduceTransparency) private var opaque
    func body(content: Content) -> some View {
        let shape=RoundedRectangle(cornerRadius:26,style:.continuous)
        if !floating || opaque {
            content.background(Color(uiColor:.secondarySystemGroupedBackground),in:shape)
        } else if #available(iOS 26,*) {
            content.glassEffect(.regular,in:shape)
        } else {
            content.background(.regularMaterial,in:shape)
        }
    }
}

// Selection follows a fresh vehicle report. A tap only opens the review sheet.
struct SentryIndicator:View {
    let reading:SentryReading
    private var status:String {
        guard let at=reading.at else {return reading.text}
        let stamp=at.formatted(date:Calendar.current.isDateInToday(at) ? .omitted:.numeric,time:.shortened)
        return reading.text+" · "+stamp+" 上报"
    }
    var body:some View {
        HStack(spacing:10) {
            let active=reading.current==true
            Image(systemName:active ? "checkmark.shield.fill":"shield")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size:22,weight:.medium))
                .foregroundStyle(active ? Color.teal:Color.secondary)
                .frame(width:36,height:36)
                .background((active ? Color.teal:Color.secondary).opacity(0.11),in:Circle())
                .accessibilityHidden(true)
            VStack(alignment:.leading,spacing:3) {
                Text("哨兵模式").font(.subheadline.weight(.semibold))
                Text(status).font(.caption).monospacedDigit()
                    .foregroundStyle(reading.phase == .waiting || reading.phase == .conflict ? Color.orange:Color.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }
        }.accessibilityElement(children:.combine).accessibilityIdentifier("sentry.status")
    }
}

struct SentryBar:View {
    @ObservedObject var store:DriveStore
    @ObservedObject var relay:ControlRelay
    var compact=false
    var inline=false
    var embedded=false
    @State private var prompt=ControlRequest()
    @Environment(\.dynamicTypeSize) private var size

    private func choices(_ reading:SentryReading)->some View {
        HStack(spacing:2) {
            ForEach([false,true],id:\.self) { target in
                let active=reading.current==target
                let item:CarAction=target ? .sentryOn:.sentryOff
                Button {
                    let fresh=store.sentryReading(at:Date())
                    guard fresh.current != target,fresh.phase != .waiting,!relay.opening else {return}
                    prompt.begin(item,relay:relay,store:store)
                } label:{
                    Text(inline ? (target ? "开":"关") : (target ? "开启":"关闭")).font(.subheadline.weight(active ? .semibold:.medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .frame(minWidth:inline ? 44:52,minHeight:44)
                        .foregroundStyle(active ? Color.primary:Color.secondary)
                        .background {
                            if active {
                                Capsule().fill(Color(uiColor:.secondarySystemGroupedBackground))
                                    .padding(.vertical,3).shadow(color:.black.opacity(0.12),radius:2,y:1)
                            }
                        }.contentShape(Capsule())
                }.buttonStyle(HomePress(reported:active))
                .accessibilityLabel(item.label).accessibilityValue(active ? "上报状态":"核对后操作")
                .accessibilityAddTraits(active ? .isSelected:[])
                .accessibilityIdentifier("control."+item.id)
                .disabled(active || store.roadSignal || relay.opening || reading.phase == .waiting)
            }
        }.padding(.horizontal,3).background(Color(uiColor:.tertiarySystemFill),in:Capsule())
    }

    private func strip(_ reading:SentryReading)->some View {
        HStack(spacing:7) {
            Image(systemName:reading.current == true ? "checkmark.shield.fill":"shield")
                .foregroundStyle(reading.current == true ? Color.teal:Color.secondary).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:1) {
                Text("哨兵").font(.subheadline.weight(.medium)).fixedSize()
                if reading.phase != .recent && reading.phase != .demo {
                    Text(reading.text).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                }
            }.accessibilityElement(children:.ignore)
                .accessibilityLabel("哨兵模式，"+reading.text).accessibilityIdentifier("sentry.status")
            choices(reading)
        }.fixedSize(horizontal:true,vertical:false)
    }

    var body:some View {
        TimelineView(.periodic(from:.now,by:15)) { tick in
            let reading=store.sentryReading(at:tick.date)
            if inline {
                strip(reading)
            } else {
                VStack(alignment:.leading,spacing:8) {
                    let layout=size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment:.leading,spacing:10)):AnyLayout(HStackLayout(spacing:6))
                    layout {
                        SentryIndicator(reading:reading).frame(maxWidth:.infinity,alignment:.leading)
                        HStack(spacing:4) {
                            if !compact && store.automaticChecks {
                                Button {Task {await store.refreshForSentry()}} label:{
                                    Image(systemName:"arrow.clockwise").frame(width:44,height:44)
                                }.buttonStyle(.plain).foregroundStyle(Color.accentColor)
                                    .accessibilityIdentifier("sentry.refresh").accessibilityLabel("刷新哨兵状态")
                                    .disabled(relay.opening || store.roadSignal)
                            }
                            choices(reading)
                        }
                    }
                    if !compact && reading.phase != .demo {
                        Text(reading.explanation).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
                .padding(.horizontal,14).padding(.vertical,compact ? 8:13)
                .background { if !embedded { Color.clear.modifier(ControlSurface()) } }
            }
        }.modifier(ControlPrompt(relay:relay,store:store,prompt:$prompt))
    }
}

private extension SentryReading {
    var explanation:String {
        switch phase {
        case .demo:"演示模式不连接车，不会发送指令。"
        case .missing,.conflict:"未取得明确的开关信号。请刷新车况，或在极氪 App 核对。"
        case .previous:"上次状态仅供参考。操作前需 15 分钟内的静止 P 挡上报。"
        case .waiting:"已请求更改，等待新的车辆上报。请在极氪 App 核实。"
        case .unavailable:"请检查手机直连和同步状态。"
        case .recent:"开启不代表正在录像。"
        }
    }
}

// These are fixed commands. Only a vehicle report can select a side of the control.
private extension ControlRelay {
    func awaitingReport(_ items:[CarAction],since report:Date?,at now:Date)->Bool {
        let stamp=report ?? .distantPast
        if let owner,let start=owner.started,stamp<=start,
           items.contains(where:{$0.id==owner.review.action.rawValue}),
           owner.outcome != .denied,owner.outcome != .rejected {return true}
        if let run,items.contains(run.action),stamp<=run.started {
            return run.waiting(at:now) || (run.outcome == .success && run.inWindow(now))
        }
        return false
    }
}

private struct VehicleCommandPair:View {
    let first:CarAction
    let second:CarAction
    @ObservedObject var store:DriveStore
    @ObservedObject var relay:ControlRelay
    var compact=false
    let select:(CarAction)->Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumb
    @AppStorage(OwnerClimate.key) private var climateDefault=OwnerClimate.original.rawValue
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
    private var air:Bool {first == .airOn || first == .airOff}

    private func choices(_ active:CarAction?)->some View {
        HStack(spacing:0) {
            ForEach([first,second]) { item in
                let current=item==active
                Button {select(item)} label:{
                    Image(systemName:item.symbol)
                        .font(.system(size:compact ? 20:21,weight:.medium))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(current ? Color.white:Color.primary.opacity(0.86))
                        .frame(width:44,height:44)
                        .background {
                            if current {
                                Circle().fill(Color(uiColor:.systemBlue))
                                    .matchedGeometryEffect(id:"report",in:thumb)
                            } else {
                                Circle().fill(.primary.opacity(scheme == .dark ? 0.13:0.055))
                            }
                        }
                        .overlay(alignment:.topTrailing) {
                            if current && distinguish {
                                Image(systemName:"checkmark.circle.fill").symbolRenderingMode(.palette)
                                    .foregroundStyle(.white,.black).font(.caption)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minWidth:44,maxWidth:.infinity,minHeight:44)
                        .contentShape(Rectangle())
                }.buttonStyle(HomePress())
                    .accessibilityIdentifier((compact ? "garage.action.":"control.")+item.id)
                    .accessibilityLabel(item.label)
                    .accessibilityValue(current ? "上报状态":"")
                    .accessibilityHint(relay.requiresVerification ? "先核对操作和车辆，确认后还需验证身份":"请核对操作和车辆后确认")
                    .accessibilityAddTraits(current ? .isSelected:[])
                    .disabled(relay.opening || store.roadSignal)
            }
        }
        .animation(reduceMotion ? nil:.snappy(duration:0.24),value:active)
    }

    private func pair(at now:Date)->some View {
        let signals=DuoSignals(store:store,now:now)
        let waiting=relay.awaitingReport([first,second],since:signals.statusAt,at:now)
        let stale=signals.statusAt.map{now.timeIntervalSince($0)>900} ?? false
        let status:CarAction? = {
            guard !waiting,!stale,store.detailNote==nil,!store.roadSignal else {return nil}
            if !air {return signals.locked.map{$0 ? .lock:.unlock}}
            guard store.automaticChecks,store.syncError==nil,let value=store.remoteClimate,
                  let frame=store.matchedFrame,frame.at==value.at,!frame.old(now) else {return nil}
            return value.on ? .airOn:.airOff
        }()
        let caption:String = {
            if waiting {return compact ? (air ? "空调 · 待上报":"车锁 · 待上报"):"待上报"}
            if air {
                if compact,let temp=signals.cabin {
                    return "车内 "+temp.formatted(.number.precision(.fractionLength(0...1)))+"°"
                }
                let state=status.map{$0 == .airOn ? "已开启":"已关闭"} ?? "待确认"
                return compact ? "空调 · "+state:state
            }
            if let status {return status == .lock ? "已上锁":"未上锁"}
            if stale,let locked=signals.locked {return locked ? "上次已锁":"上次未锁"}
            return signals.lockInferred ? "推测已锁":(compact ? "车锁 · 待确认":"待确认")
        }()
        let title=air ? "空调":"车锁"
        let layout=compact || size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment:compact ? .center:.leading,spacing:compact ? 0:10))
            : AnyLayout(HStackLayout(spacing:12))
        return layout {
            if compact {
                choices(status)
                Text(caption)
                    .font(.caption.weight(.medium)).foregroundStyle(.primary.opacity(0.82))
                    .lineLimit(1).minimumScaleFactor(0.8).monospacedDigit()
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                    .accessibilityLabel(title+"，"+caption)
            } else {
                VStack(alignment:.leading,spacing:4) {
                    Text(air ? "远程空调":title).font(.body.weight(.semibold))
                    Text(caption).font(.subheadline).foregroundStyle(.secondary)
                    if air {
                        Text("预设 "+(OwnerClimate(rawValue:climateDefault) ?? .original).caption)
                            .font(.caption).foregroundStyle(.secondary)
                            .accessibilityHint("确认时可调")
                    }
                }.fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                choices(status).frame(maxWidth:size.isAccessibilitySize ? .infinity:120)
            }
        }
    }
    var body:some View {
        TimelineView(.periodic(from:.now,by:15)){ tick in pair(at:tick.date) }
    }
}

struct HomeControls:View {
    @ObservedObject var relay:ControlRelay
    @ObservedObject var store:DriveStore
    var floating=false
    let openAll:()->Void
    @State private var prompt=ControlRequest()
    @State private var editing=false
    @State private var home=HomeActions(ids:UserDefaults.standard.stringArray(forKey:"garage.actions") ?? [])
    @Environment(\.dynamicTypeSize) private var typeSize
    private var keyHeight: CGFloat { floating ? 100 : 88 }

    private func edit() { editing=true }

    private func key<Content: View>(_ item: CarAction, @ViewBuilder content: (Bool) -> Content) -> some View {
        let native=OwnerAction(rawValue:item.id) != nil
        let ready=native || item == .status || relay.marked(item)
        return Button {prompt.begin(item,relay:relay,store:store)} label:{
            content(ready).contentShape(Rectangle())
        }.buttonStyle(HomePress()).disabled(relay.opening)
            .disabled((native || item.parkedOnly) && ready && store.roadSignal)
            .accessibilityIdentifier("garage.action."+item.id)
            .accessibilityLabel(item.label)
            .accessibilityValue(item == .status ? "打开本机车况中心" : native ? (relay.requiresVerification ? "App 内车控，需核对车辆和机主身份":"App 内车控，需核车确认") : ready ? item.hint:"配置快捷指令")
    }

    private func single(_ item: CarAction, large: Bool = false) -> some View {
        key(item) { ready in
            VStack(spacing:0) {
                Image(systemName:item.symbol).font(.system(size:20,weight:.medium))
                    .symbolRenderingMode(.monochrome).foregroundStyle(.primary.opacity(0.84))
                    .frame(width:44,height:44)
                    .background(Color(uiColor:.tertiarySystemFill),in:Circle())
                Text(item.compactLabel)
                    .font(large ? .footnote.weight(.semibold):.caption.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.82)).multilineTextAlignment(.center)
                    .lineLimit(large || item.compactLabel.count > 4 ? 2:1).minimumScaleFactor(0.74)
                    .frame(minHeight:large ? 36:nil,maxHeight:large ? nil:.infinity)
            }.padding(.horizontal,1).padding(.vertical,large ? 8:0)
                .frame(maxWidth:.infinity,minHeight:large ? 100 : keyHeight-12)
                .overlay(alignment:.topTrailing) {
                    if item.needsHomeShortcut {
                        Image(systemName:ready ? "arrow.up.right" : "plus.circle.fill")
                            .font(.system(size:12,weight:.semibold)).foregroundStyle(.primary.opacity(0.75))
                            .padding(4).accessibilityHidden(true)
                    }
                }
        }
    }

    private var more:some View {
        VStack(spacing:0) {
            Button(action:openAll) {
                Image(systemName:"square.grid.2x2").frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("全部车控").accessibilityIdentifier("garage.controls")
            Button(action:edit) {
                Image(systemName:"slider.horizontal.3").frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("编辑常用车控").accessibilityIdentifier("garage.edit")
        }.font(.body.weight(.medium)).buttonStyle(.plain)
    }

    private func heading(narrow:Bool=false) -> some View {
        HStack(spacing:typeSize.isAccessibilitySize ? 8:2) {
            if typeSize >= .xxLarge {
                Text("常用车控").font(.headline)
            } else {
                SentryBar(store:store,relay:relay,compact:true,inline:true)
            }
            Spacer(minLength: 0)
            Button(action:edit) {
                Image(systemName:"slider.horizontal.3").font(.body.weight(.medium)).frame(width:44,height:44).contentShape(Rectangle())
            }.accessibilityLabel("编辑常用车控").accessibilityIdentifier("garage.edit")
            Button(action:openAll) {
                if typeSize >= .xxLarge || narrow {
                    Image(systemName:"square.grid.2x2").font(.body.weight(.medium)).frame(width:44,height:44).contentShape(Rectangle())
                } else {
                    HStack(spacing:4){Text("全部车控");Image(systemName:"chevron.right").font(.caption.bold())}
                        .font(.subheadline.weight(.medium)).frame(minHeight:44).contentShape(Rectangle())
                }
            }.foregroundStyle(.tint).accessibilityLabel("车辆控制").accessibilityIdentifier("garage.controls")
        }.buttonStyle(.plain)
    }

    private func deck(width: CGFloat) -> some View {
        let clusters = HomeCluster.layout(home.actions)
        let gap:CGFloat = floating ? 8:6
        let room = width - 20 - (floating ? 44+gap : 0) - CGFloat(clusters.count-1)*gap
        let unit = max(46, room / CGFloat(home.actions.count))
        return HStack(spacing:gap) {
            ForEach(clusters) { group in
                if let second = group.second {
                    VehicleCommandPair(first:group.first,second:second,store:store,relay:relay,compact:true) {
                        prompt.begin($0,relay:relay,store:store)
                    }.frame(width:unit*2)
                    .overlay(alignment:.trailing) {
                        if group.id != clusters.last?.id {
                            Rectangle().fill(Color(uiColor:.separator)).frame(width:0.5,height:26)
                                .offset(x:gap/2,y:-8).allowsHitTesting(false)
                        }
                    }
                } else {
                    single(group.first).frame(width:unit)
                }
            }
            if floating {more}
        }.padding(.horizontal,10).padding(.top,floating ? 6:12).padding(.bottom,floating ? 6:0)
    }

    @ViewBuilder private var controls:some View {
        if typeSize.isAccessibilitySize {
            if floating {
                ScrollView(.horizontal) {
                    HStack(spacing:10) {
                        ForEach(home.actions){item in single(item,large:true).frame(width:128).modifier(ControlSurface(floating:true))}
                        more
                    }
                }
            } else {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:125),spacing:9)],spacing:9) {
                    ForEach(home.actions){item in single(item,large:true).modifier(ControlSurface())}
                }
            }
        } else {
            GeometryReader { geo in
                if geo.size.width < (floating ? 350 : 304) {
                    ScrollView(.horizontal) {deck(width:geo.size.width)}.scrollIndicators(.hidden)
                } else {
                    deck(width:geo.size.width)
                }
            }.frame(height:keyHeight)
        }
    }

    var body:some View {
        VStack(spacing: floating ? 6:4) {
            if floating {
                if typeSize.isAccessibilitySize {controls}
                else {controls.modifier(ControlSurface(floating:true))}
            } else if typeSize >= .xxLarge {
                heading().padding(.horizontal,4)
                if typeSize.isAccessibilitySize {controls}
                else {controls.modifier(ControlSurface())}
                SentryBar(store:store,relay:relay,compact:true)
            } else {
                VStack(spacing:0) {
                    controls
                    Divider().padding(.horizontal,16)
                    GeometryReader { geo in
                        heading(narrow:geo.size.width<320)
                    }.frame(height:44).padding(.horizontal,14).padding(.vertical,4)
                }.modifier(ControlSurface())
            }
            if store.roadSignal || relay.hasMessage {
                VStack(alignment:.leading,spacing:5) {
                    if store.roadSignal {
                        Label(DuoSignals(store:store,now:Date()).isMoving ? "行驶中 · 停妥后再操作":"车辆在挡或信号冲突，请停妥并等新上报。",systemImage:"info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if relay.hasMessage {
                        ControlReceipt(relay:relay,store:store).accessibilityIdentifier("garage.receipt")
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,12).padding(.vertical,7)
                    .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
            }
        }
        .onAppear {
            let saved=HomeActions(ids:UserDefaults.standard.stringArray(forKey:"garage.actions") ?? [])
            if home.actions != saved.actions {home=saved}
        }
        .sheet(isPresented:$editing) {
            HomeControlEditor(draft:home) { new in
                home=new
                UserDefaults.standard.set(new.actions.map(\.id),forKey:"garage.actions")
            }
        }
        .modifier(ControlPrompt(relay:relay,store:store,prompt:$prompt))
    }
}

private struct HomeControlEditor:View {
    @State var draft:HomeActions
    let save:(HomeActions)->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            List {
                Section {
                    ForEach(draft.actions.indices,id:\.self){i in
                        Picker(selection:Binding(get:{draft.actions[i]},set:{ draft.replace(i,with:$0) })) {
                            Section("App 内车控") {
                                ForEach(HomeActions.initial + [.sentryOn,.sentryOff]){item in Text(item.label).tag(item)}
                            }
                            Section("本机查看") {
                                Text(CarAction.status.label).tag(CarAction.status)
                            }
                            Section("系统快捷指令 ↗") {
                                ForEach(CarAction.all.filter(\.needsHomeShortcut)){item in Text(item.label+" ↗").tag(item)}
                            }
                        } label:{Label("位置 \(i+1)",systemImage:draft.actions[i].symbol)}
                            .pickerStyle(.navigationLink).accessibilityIdentifier("garage.slot.\(i)")
                    }
                } header:{Text("从左到右")} footer:{
                    Text(draft.actions.contains(where:\.needsHomeShortcut)
                         ? "↗ 通过系统快捷指令执行，＋ 表示尚未关联。选择已有动作可交换位置。"
                         : "当前五项都在 App 内使用。选择已有动作可交换位置。")
                }
                Button("恢复默认排列"){draft=HomeActions(ids:[])}
            }
            .navigationTitle("编辑常用车控").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction){Button("取消"){dismiss()}}
                ToolbarItem(placement:.confirmationAction){
                    Button("保存"){save(draft);dismiss()}.accessibilityIdentifier("garage.save")
                }
            }
        }.tint(Color(uiColor:.systemBlue))
    }
}

struct ControlPanel: View {
    @ObservedObject var relay:ControlRelay
    @ObservedObject var store:DriveStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var seat:CabinSeat = .driver
    @State private var prompt=ControlRequest()
    @State private var managing=false
    @State private var shortcuts=false
    private var accent:Color {scheme == .dark ? Color(red:0.48,green:0.81,blue:1):Color(red:0,green:0.34,blue:0.71)}
    private var configured:Int {relay.consent.known.count}

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                let wide = geo.size.width >= 604
                if !shortcuts {
                    ScrollView {
                        VStack(spacing:14) {
                            summary.frame(maxWidth:480)
                            if wide {
                                HStack(alignment:.top,spacing:16) {
                                    VStack(spacing:14) {
                                        OwnerVehicleCard(store:store,wide:true){request(.status)}
                                        verification
                                    }.frame(maxWidth:.infinity)
                                    VStack(spacing:14){nativeControls;SentryBar(store:store,relay:relay)}.frame(maxWidth:.infinity)
                                }
                            } else {
                                vehicleRow
                                nativeControls
                                SentryBar(store:store,relay:relay)
                                verification
                            }
                            if !store.isDemo {
                                Text("非官方直连 · 每次操作均需核车确认")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }.padding(.horizontal,16).padding(.vertical,12)
                    }
                } else if wide {
                    HStack(alignment:.top,spacing:16) {
                        ScrollView {VStack(spacing:16){summary; access; climate; seats}.padding(.vertical,10)}
                        ScrollView {VStack(spacing:16){power; protection; configuration}.padding(.vertical,10)}
                    }.padding(.horizontal,18)
                }else{
                    ScrollView {
                        VStack(spacing:14) {summary; access; climate; seats; power; protection; configuration}
                            .padding(.horizontal,16).padding(.vertical,10)
                    }
                }
            }
            .background(Color(uiColor:.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("车辆控制")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar{
                ToolbarItem(placement:.cancellationAction){
                    Button {dismiss()}label:{Image(systemName:"xmark")}.accessibilityLabel("返回座驾").accessibilityIdentifier("control.close")
                }
                if shortcuts && !store.isDemo {
                    ToolbarItem(placement:.primaryAction){
                        Button{managing=true}label:{Image(systemName:"slider.horizontal.3")}.accessibilityLabel("管理快捷指令")
                    }
                }
            }
            .safeAreaInset(edge:.bottom) {
                if relay.hasMessage {
                    ControlReceipt(relay:relay,store:store).padding(.horizontal,12).padding(.vertical,5)
                        .background(.regularMaterial,in:RoundedRectangle(cornerRadius:20))
                        .padding(.horizontal,15).padding(.bottom,6).accessibilityIdentifier("control.receipt")
                }
            }
            .sheet(isPresented:$managing){ShortcutManager(relay:relay,store:store)}
            .onChange(of:store.isDemo){_,_ in managing=false}
        }
        .tint(accent)
        .modifier(ControlPrompt(relay:relay,store:store,prompt:$prompt))
    }

    private func request(_ item:CarAction) {prompt.begin(item,relay:relay,store:store,official:shortcuts && item != .status)}

    private var summary:some View {
        VStack(alignment:.leading,spacing:8){
            Picker("车控方式",selection:$shortcuts) {
                Text("App 内").tag(false)
                Text("系统快捷指令 ↗").tag(true)
            }.pickerStyle(.segmented).disabled(relay.opening)
            if shortcuts {
                Text("已关联 \(configured)/\(CarAction.all.count) 项。跳转前请核对极氪 App 当前车辆。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if store.isDemo {
                Text("演示模式 · 不发送指令").font(.footnote).foregroundStyle(.secondary)
            } else if !shortcuts && !store.automaticChecks {
                Text("请先在「更多 → 自动同步」启用手机直连。也可单独选择系统快捷指令。").font(.footnote).foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private var vehicleRow:some View {
        TimelineView(.periodic(from:.now,by:10)) { tick in
            let cabin=DuoSignals(store:store,now:tick.date).cabin
            Button {request(.status)} label:{
                HStack(spacing:10) {
                    VStack(alignment:.leading,spacing:3) {
                        Text(store.vehicle.model).font(.headline)
                        Text(store.syncHint).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                    if let cabin {
                        Text("车内 "+cabin.formatted(.number.precision(.fractionLength(0...1)))+"°")
                            .font(.subheadline.weight(.medium)).monospacedDigit()
                    }
                    Image(systemName:"chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                }.frame(minHeight:44).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal,8)
                .accessibilityHint("查看车况中心").accessibilityIdentifier("owner.car")
        }
    }
    private var verification:some View {
        VStack(alignment:.leading,spacing:3) {
            Toggle("车控前验证身份",isOn:Binding(get:{relay.requiresVerification},set:relay.setVerification))
                .font(.subheadline.weight(.medium)).frame(minHeight:44)
                .disabled(relay.opening).accessibilityIdentifier("control.verification")
            if let notice=relay.verificationNotice {
                Text(notice).font(.footnote).foregroundStyle(.orange)
            }
            Text(relay.requiresVerification
                ? "每次车控或关闭此开关都需指纹、面容或设备密码。"
                : "拿到已解锁手机的人也能控车，包括解锁车辆。")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(.horizontal,8)
    }
    private var nativeControls:some View {
        VStack(spacing:12) {
            VehicleCommandPair(first:.airOn,second:.airOff,store:store,relay:relay,select:request)
            Divider()
            VehicleCommandPair(first:.lock,second:.unlock,store:store,relay:relay,select:request)
            Divider()
            key(.horn,"鸣笛寻车","speaker.wave.2.fill")
            Text(store.roadSignal ? "车辆信号异常或仍在挡，请停妥并等待新上报。":"解锁请到车旁，鸣笛请留意周围。")
                .font(.caption).foregroundStyle(store.roadSignal ? Color.orange:Color.secondary)
        }.controlCard()
    }
    private var access:some View{
        VStack(alignment:.leading,spacing:12) {
            title("车锁与寻车","lock.shield")
            pair(.lock,.unlock,first:"上锁",second:"解锁",icon1:"lock",icon2:"lock.open")
            pair(.flash,.horn,first:"闪灯",second:"闪灯鸣笛")
            Text(store.roadSignal ? "车辆信号异常或仍在挡，请停妥并等待新上报。":"请停妥后操作。解锁前请到车旁，鸣笛前留意周围。")
                .font(.caption).foregroundStyle(.secondary)
        }.controlCard()
    }
    private var climate:some View{
        VStack(alignment:.leading,spacing:13){
            title("空调","fan.fill")
            pair(.airOn,.airOff,first:"打开空调",second:"关闭空调",icon1:CarAction.airOn.symbol,icon2:CarAction.airOff.symbol)
            Divider()
            title("方向盘加热","steeringwheel")
            pair(.wheelOn,.wheelOff)
        }.controlCard()
    }
    private var seats:some View{
        VStack(alignment:.leading,spacing:14){
            title("座椅舒适","carseat.left.fill")
            Picker("座位",selection:$seat){
                ForEach(CabinSeat.allCases){s in Text(s.rawValue).tag(s)}
            }.pickerStyle(.segmented)
            pair(.heat(seat),.ventilate(seat),first:"加热",second:"通风",icon1:"heat.waves",icon2:"wind")
            Divider()
            Text("关闭不区分座位").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            pair(.heatOff,.fanOff,first:"关闭加热",second:"关闭通风")
        }.controlCard()
    }
    private var power:some View{
        VStack(alignment:.leading,spacing:14){
            title("充电","bolt.car.fill")
            if let latest=store.latest {
                HStack(alignment:.firstTextBaseline){
                    Text(latest.batteryText).font(.system(size:31,weight:.medium,design:.rounded))
                    Spacer()
                    Text(store.currentNote).font(.caption).foregroundStyle(store.stale ? Color.orange:Color.secondary)
                }
            }
            pair(.chargeStart,.chargeStop,first:"开始充电",second:"停止充电")
            TimelineView(.periodic(from:.now,by:30)) { _ in
                Label(store.matchedFrame?.powerLabel ?? "插枪与充电状态待确认",systemImage:"powerplug")
                    .font(.subheadline.weight(.medium))
            }
            Text("操作前请在极氪核对车辆、充电条件和费用。").font(.caption).foregroundStyle(.secondary)
        }.controlCard()
    }
    private var protection:some View{
        VStack(alignment:.leading,spacing:12){
            TimelineView(.everyMinute) { tick in SentryIndicator(reading:store.sentryReading(at:tick.date)) }
            Text("哨兵开关将打开系统快捷指令。").font(.caption).foregroundStyle(.secondary)
            pair(.sentryOn,.sentryOff)
            Divider()
            Button {request(.status)} label:{
                Label("车况中心",systemImage:"car.side").frame(maxWidth:.infinity,alignment:.leading).frame(minHeight:44)
            }
            Button {prompt.begin(.status,relay:relay,store:store,official:true)}label:{
                HStack{
                    Image(systemName:"car.side.lock")
                    Text("通过极氪快捷指令查询")
                    Spacer()
                    Image(systemName:relay.marked(.status) ? "arrow.up.right":"plus.circle")
                }.font(.subheadline.weight(.semibold)).frame(minHeight:44)
            }.accessibilityIdentifier("control.status")
        }.controlCard()
    }
    private var configuration:some View{
        VStack(alignment:.leading,spacing:10){
            Button {managing=true} label: {
                HStack{Label("管理快捷指令",systemImage:"slider.horizontal.3");Spacer();Image(systemName:"chevron.right")}
                    .font(.headline).frame(minHeight:44)
            }
            .disabled(store.isDemo)
            Text("保留可取消提醒，运行前核车。找不到指令时，请在「快捷指令」中搜索「极氪车主手记」，检查 iCloud 同步。")
                .font(.footnote).foregroundStyle(.secondary)
        }.controlCard()
    }
    private func title(_ text:String,_ icon:String)->some View {
        Label {Text(text).font(.headline)} icon:{Image(systemName:icon).foregroundStyle(accent)}
    }
    private func pair(_ a:CarAction,_ b:CarAction,first:String="打开",second:String="关闭",icon1:String?=nil,icon2:String?=nil)->some View {
        HStack(spacing:10){key(a,first,icon1);key(b,second,icon2)}
    }
    private func key(_ item:CarAction,_ name:String,_ icon:String?)->some View{
        let native = !shortcuts && OwnerAction(rawValue:item.id) != nil
        let marked=native || relay.marked(item)
        return Button{request(item)} label:{
            let label=HStack(spacing:5){
                if let icon{ Image(systemName:icon) }
                Text(name)
                if !marked {Image(systemName:"plus.circle").font(.caption)}
            }.font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.82)
                .frame(maxWidth:.infinity,minHeight:45)
            if native {
                label.controlGlass(marked)
            } else {
                label.background((marked ? accent:Color.secondary).opacity(0.09),in:Capsule())
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(.plain).foregroundStyle(marked ? accent:Color.primary)
        .accessibilityLabel(item.label).accessibilityValue(native ? (relay.requiresVerification ? "App 内执行，需验证身份":"App 内执行，需核车确认"):marked ? item.hint:"配置快捷指令")
        .disabled(relay.opening || ((native || item.parkedOnly) && marked && store.roadSignal))
        .accessibilityIdentifier("control."+item.id)
    }
}

private struct ShortcutManager:View {
    @ObservedObject var relay:ControlRelay
    @ObservedObject var store:DriveStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected:CarAction?
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(CarAction.all){item in
                        Button{selected=item} label:{
                            HStack{
                                Text(item.label).foregroundStyle(.primary)
                                Spacer()
                                if relay.marked(item){Label("已关联",systemImage:"checkmark").font(.caption)}
                                else{Image(systemName:"plus.circle")}
                            }
                        }
                    }
                } header: {Text("极氪汽车 · 按需配置")}
                footer: {Text("本机只记录已关联的动作。「极氪车主手记」无法读取 iPhone 的快捷指令库或确认执行结果。请核对同名指令与极氪当前选车。")}
            }.navigationTitle("管理快捷指令").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.confirmationAction){Button("完成"){dismiss()}}}
            .sheet(item:$selected){item in ShortcutSetup(item:item,relay:relay,store:store)}
        }
    }
}

private struct ShortcutSetup:View {
    let item:CarAction
    @ObservedObject var relay:ControlRelay
    @ObservedObject var store:DriveStore
    @Environment(\.dismiss) private var dismiss
    @State private var acknowledged=false
    @State private var copied=false
    @State private var failed=false
    private var marked:Bool {relay.marked(item)}
    private func open(_ url: URL?) {
        guard !store.isDemo, let url, url.host=="create-shortcut" || url.host=="open-shortcut",url.scheme=="shortcuts" else{return}
        #if targetEnvironment(simulator)
        failed=true
        #else
        UIApplication.shared.open(url,options:[:]){ok in failed = !ok}
        #endif
    }
    var body:some View {
        NavigationStack {
            List {
                Section {
                    Text(item.label).font(.title2.bold()).accessibilityIdentifier("control.setup.title")
                    Text(item.note).font(.subheadline).foregroundStyle(.secondary)
                }
                Section(marked ? "1　已关联的指令名":"1　命名快捷指令"){
                    Button{
                        guard !store.isDemo else{return}
                        UIPasteboard.general.setItems([["public.utf8-plain-text":item.shortcut]],
                            options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(300)])
                        copied=true
                    }label:{
                        HStack{
                            Text(item.shortcut).font(.body.weight(.medium)).foregroundStyle(.primary).textSelection(.enabled)
                            Spacer()
                            Label(copied ? "已复制":"复制",systemImage:copied ? "checkmark":"doc.on.doc").font(.caption)
                        }
                    }.accessibilityIdentifier("control.setup.copy")
                    if !marked {
                        Button("新建快捷指令"){open(URL(string:"shortcuts://create-shortcut"))}
                    }
                }
                Section(marked ? "2　核对官方动作":"2　添加极氪汽车的动作"){
                    LabeledContent("动作",value:item.spec.official)
                    if let option=item.spec.option {LabeledContent("固定参数",value:option)}
                    Text(marked ? "请确认同名指令先显示可取消的提醒，再执行上方动作。更换车辆或修改指令后，请重新核对。" : "先添加“显示提醒”，写明操作并保留取消按钮。再搜索“极氪汽车”，选上面的动作和参数，按复制的名称保存。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("打开同名指令检查"){open(item.editorURL)}
                    if failed {Text("请在 iPhone 上手动打开“快捷指令”编辑器。").foregroundStyle(.orange)}
                }
                Section {
                    Toggle("已自行创建并核对名称、车辆和动作，保留了可取消的提醒",isOn:$acknowledged)
                        .accessibilityIdentifier("control.setup.acknowledge")
                    Button("保存关联，不运行"){
                        guard acknowledged else{return}
                        relay.mark(item,true,store:store)
                        dismiss()
                    }.disabled(!acknowledged).accessibilityIdentifier("control.setup.save")
                    if marked {
                        Button("取消本机关联",role:.destructive){relay.mark(item,false,store:store);dismiss()}
                    }
                } header:{Text("3　回到「极氪车主手记」")} footer:{
                    Text("每条指令只保留一项官方车控动作。如果没有对应动作，请勿关联。不要用同名的其他指令。")
                }
            }.navigationTitle("配置快捷指令").navigationBarTitleDisplayMode(.inline)
            .toolbar {ToolbarItem(placement:.cancellationAction){
                Button("取消"){dismiss()}.accessibilityIdentifier("control.setup.close")
            }}
        }
    }
}

private extension View {
    func controlCard()->some View {
        padding(16).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color(uiColor:.secondarySystemGroupedBackground),in:RoundedRectangle(cornerRadius:24,style:.continuous))
    }
    @ViewBuilder func controlGlass(_ marked:Bool)->some View {
        if #available(iOS 26,*) {
            glassEffect(.regular.tint(marked ? Color.blue.opacity(0.18):Color.clear).interactive(),in:Capsule())
        }else{background(.thinMaterial,in:Capsule())}
    }
}

// Initializer is restricted to this native control surface. No URL or intent
// handler can supply an approval, a request body or a vehicle identifier.
struct OwnerApproval:Sendable {
    let review:OwnerReview
    fileprivate init(_ review:OwnerReview) {self.review=review}
}

extension ControlRelay {
    func executeOwner(_ review:OwnerReview,store:DriveStore) async {
        guard preview==review.action,!opening,canDispatch() else {return}
        preview=nil
        clearReceipt()
        opening=true
        owner=OwnerFlight(review:review)
        defer {opening=false}
        let app=UIApplication.shared
        func current()->Bool {
            !Task.isCancelled && owner?.review.id==review.id && store.revision==review.revision &&
                store.automaticChecks && app.applicationState == .active && app.isProtectedDataAvailable
        }
        func ready()->Bool {
            current() && store.syncError==nil && store.detailNote==nil && !store.roadSignal &&
                store.matchedFrame?.at==review.report && Date()<review.expires
        }
        guard ready() else {owner?.outcome = .notSent("车况或确认时间已变化，请重新核对。");return}
        #if targetEnvironment(simulator)
        owner?.outcome = .notSent("模拟器仅供演练，不会发送车控。")
        return
        #else
        if requiresVerification {
            let details=review.climate.map{"，"+$0.caption} ?? ""
            let reason="核实机主身份并对尾号 "+review.suffix+" 的车辆执行"+review.action.title+details+"。"
            guard await verifyOwner(reason) else {owner?.outcome = .cancelled;return}
        }
        guard ready() else {
            owner?.outcome = .notSent("页面、车辆或上报已变化，请重新核对。");return
        }
        let started=Date()
        if review.action.sentryTarget != nil {store.markSentryRequest(started)}
        owner?.started=started
        owner?.outcome = .sending
        // The anonymous hold also prevents an accidental repeat after relaunch.
        UserDefaults.standard.set(started.timeIntervalSince1970+90,forKey:Self.delayKey)
        let reply:PhoneReply
        do {reply=try await PhoneFeed.shared.send(OwnerApproval(review))}
        catch {
            UserDefaults.standard.removeObject(forKey:Self.delayKey)
            if owner?.review.id==review.id {
                if review.action.sentryTarget != nil {store.markSentryRequest(nil)}
                owner?.started=nil
                owner?.outcome = .notSent(error.localizedDescription)
            }
            return
        }
        guard owner?.review.id==review.id else {return}
        let outcome:OwnerOutcome
        switch reply.status {
        case "accepted":
            guard let token=reply.ticket else {owner?.outcome = .unknown;return}
            owner?.outcome = .pending
            outcome=await pollOwner(token,review:review,store:store,until:started.addingTimeInterval(OwnerFlight.pollWindow))
        case "denied": outcome = .denied
        case "limited":outcome = .limited
        default:outcome = .unknown
        }
        guard owner?.review.id==review.id else {return}
        if review.action.sentryTarget != nil && (outcome == .rejected || outcome == .denied) {
            store.markSentryRequest(nil)
        }
        owner?.outcome=outcome
        guard outcome == .done || outcome == .rejected || outcome == .denied else {return}
        UserDefaults.standard.set(Date().timeIntervalSince1970+10,forKey:Self.delayKey)
        guard outcome == .done,review.action != .horn else {return}
        checking=Task { [weak self,weak store] in
            for wait in [0,20,25] {
                if wait>0 {do {try await Task.sleep(for:.seconds(wait))}catch{return}}
                guard let self,let store,!Task.isCancelled,self.owner?.review.id==review.id,
                    store.revision==review.revision,store.automaticChecks,
                    UIApplication.shared.applicationState == .active,
                    (store.phoneRetryAt ?? .distantPast)<=Date(),
                    self.owner?.observation(store,now:Date()).matches != true else {return}
                if let checked=store.phoneChecked {
                    let delay=PhoneState.controlDelay(last:checked,now:Date())
                    if delay>0 {do {try await Task.sleep(for:.seconds(delay))} catch {return}}
                }
                guard !Task.isCancelled,self.owner?.review.id==review.id,store.revision==review.revision,
                      store.automaticChecks,UIApplication.shared.applicationState == .active,
                      Date().timeIntervalSince(started)<=OwnerFlight.evidenceWindow,
                      self.owner?.observation(store,now:Date()).matches != true else {return}
                await store.refreshOwner(manual:true,afterControl:true)
            }
        }
        #endif
    }

    private func pollOwner(_ token:String,review:OwnerReview,store:DriveStore,until:Date) async ->OwnerOutcome {
        for i in 0..<15 {
            let remaining=until.timeIntervalSinceNow
            guard remaining>0 else {return .unknown}
            do {try await Task.sleep(for:.seconds(min(i<4 ? 2:5,remaining)))} catch {return .unknown}
            guard !Task.isCancelled,Date()<until,owner?.review.id==review.id,store.revision==review.revision,
                  store.automaticChecks else {return .unknown}
            // Keep the ticket only in this task. Inactive periods consume the
            // same budget and never reissue an operation on foreground return.
            guard UIApplication.shared.applicationState == .active,
                  UIApplication.shared.isProtectedDataAvailable else {continue}
            do {
                let reply=try await PhoneFeed.shared.verdict(token,review:review,until:until)
                guard Date()<=until,owner?.review.id==review.id,store.revision==review.revision else {return .unknown}
                switch reply.status {
                case "pending","network":continue
                case "done":return .done
                case "rejected":return .rejected
                case "limited":return .limited
                default:return .unknown
                }
            } catch PhoneIssue.busy {continue}
            catch PhoneIssue.limited {return .limited}
            catch {return .unknown}
        }
        return .unknown
    }
}

// Same native review and cooldown as the garage, with a one-time climate selection.
struct CommuteStartButton:View {
    @ObservedObject var store:DriveStore
    @ObservedObject var relay:ControlRelay
    let choice:OwnerClimate
    @State private var prompt=ControlRequest()
    var body:some View {
        VStack(spacing:8) {
            Button {
                prompt.begin(.airOn,relay:relay,store:store)
            } label:{
                Label("核对并开空调",systemImage:"fan.fill").font(.headline)
                    .frame(maxWidth:.infinity,minHeight:36)
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .disabled(store.roadSignal || relay.opening)
                .accessibilityIdentifier("commute.air")
            if store.roadSignal { Text("请停妥后再操作").font(.footnote).foregroundStyle(.secondary) }
            if relay.hasMessage {ControlReceipt(relay:relay,store:store)}
        }.modifier(ControlPrompt(relay:relay,store:store,prompt:$prompt,climate:choice))
    }
}
