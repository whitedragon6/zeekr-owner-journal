import Foundation
import CryptoKit
import Security

enum PhoneIssue:String, LocalizedError, Codable {
    case auth, temporary, limited, invalid, empty, network, rejected, runtime, storage, busy, sms, different, delayed
    case expired, timestamp, battery, history, save, identity
    var errorDescription:String? {
        switch self {
        case .auth: return "直连登录已失效。已暂停自动请求，请用原副账号重新登录。"
        case .limited: return "服务正在限频，暂停请求至允许重试。"
        case .invalid: return "请检查手机号、验证码和车辆授权。"
        case .empty: return "未找到已授权车辆，请在极氪 App 核对副账号。"
        case .network: return "连接超时或网络不可用，已保留原记录。"
        case .rejected: return "验证未通过，请检查验证码及账号。未自动重发短信。"
        case .runtime: return "直连组件暂时不可用，请检查安装包。原记录仍保留。"
        case .storage: return "无法读写这台手机的钥匙串。请解锁后重试。"
        case .busy: return "正在读取，请稍后再试。"
        case .sms: return "请稍等 60 秒后再申请短信。"
        case .different: return "与原直连车辆不一致，未替换记录。请核对副账号和车辆。"
        case .delayed: return "车辆上报时间或里程倒退，已保留上次记录。"
        case .temporary: return "暂时没有取得有效车况，请稍后再试。"
        case .expired: return "本次验证已过期，请重新获取验证码。"
        case .timestamp: return "未取得有效上报时间。请核对手机时间，等极氪 App 显示新上报后再试。"
        case .battery: return "没有读到有效电量。请用分享副账号在极氪 App 查看电量，等车辆更新后再试。"
        case .identity: return "车况对应的车辆与所选车辆不符，未保存。请核对选车或重新登录。"
        case .history: return "新车况与本机记录冲突，已保留原记录。请核对车辆，等下次上报后重试。"
        case .save: return "未能保存本机记录。请解锁手机并检查可用空间后重试。"
        }
    }
}

struct PhoneSample: Codable, Sendable {
    let at, checked: Int64
    let battery_pct:Double
    var range_km, odometer_km: Double?
    let tyres_kpa:[Double]?
    let cabin_c:Double?
    var signals:[String:Double]? = nil
    var climateConflict:Bool?
    var tyreConflict:Bool?
    var remoteClimate:Bool?
    var historicalValues:[Double?]?
    var frame:TelemetryFrame {
        if let historicalValues {
            return TelemetryFrame(at:point.at,checked:point.checked,values:historicalValues)
        }
        return TelemetryFrame(point:point,fields:signals)
    }

    var point:CarReading {
        CarReading(at: Date(timeIntervalSince1970:Double(at)/1000),
                   checked:Date(timeIntervalSince1970:Double(checked)/1000),
                   soc:battery_pct,range:range_km,odometer:odometer_km)
    }

    // A relink can repeat the last report without its optional display values.
    // Keep only matching display fields. Never carry over a control signal.
    mutating func reconcileDisplay(with previous:CarReading?) throws {
        guard let previous,point.at==previous.at else {return}
        guard battery_pct==previous.soc,
              range_km==nil || previous.range==nil || range_km==previous.range,
              odometer_km==nil || previous.odometer==nil || odometer_km==previous.odometer
        else {throw PhoneIssue.history}
        range_km=range_km ?? previous.range
        odometer_km=odometer_km ?? previous.odometer
    }

    func validate(now:Date) throws {
        guard at>=1_000_000_000_000, at<=checked, checked<=Int64(now.timeIntervalSince1970*1000)+1000,
              (0...100).contains(battery_pct), (0...3000).contains(range_km ?? 0),
              (0...9_999_999).contains(odometer_km ?? 0), (-50...85).contains(cabin_c ?? 0),
              tyres_kpa.map({ $0.count==4 && $0.allSatisfy{(100...500).contains($0)} }) ?? true
        else {throw PhoneIssue.temporary}
    }
}

// Accept phone numbers pasted from Contacts without stripping arbitrary text.
func mainlandMobile(_ input:String)->String? {
    guard input.utf8.count<=72 else {return nil}
    var number=input.applyingTransform(.fullwidthToHalfwidth,reverse:false) ?? input
    number.removeAll {$0.isWhitespace || $0=="-"}
    if number.hasPrefix("+86") {number.removeFirst(3)}
    else if number.hasPrefix("0086") {number.removeFirst(4)}
    guard number.range(of:#"^1[0-9]{10}$"#,options:.regularExpression) != nil else {return nil}
    return number
}

struct PhoneCheck: Codable, Sendable, Equatable {
    enum Source:String,Codable,Sendable { case login,foreground,manual,background,shortcut,control,reconnect }
    let at:Date
    let source:Source
    let changed:Bool
    let issue:PhoneIssue?
}

// The protected journal stays closed while locked. Only a bounded set of valid
// observations can wait for the next foreground merge in the device keychain.
struct PhoneState: Codable, Sendable {
    let vin:String
    var binding=UUID()
    // A keychain item may survive uninstall. Never reuse it without this install's receipt.
    static let receipt="owner.phone.confirmed"
    var authorized:Bool {
        PhoneFeed.available && UserDefaults.standard.bool(forKey:"ownerMode") &&
        UserDefaults.standard.string(forKey:Self.receipt)==binding.uuidString
    }
    var session:[String:String]
    var queue=[PhoneSample]()
    var needsLogin=false
    var failures=0
    var retryAfter=Date.distantPast
    var lastFailure:PhoneIssue?
    var lastDurationMS:Int?
    var recent:[PhoneCheck]?
    var droppedThrough:Int64?
    var mileageFloor:Double?
    var serverResume:Date?
    // Direct controls require safety fields from a single recent reply.
    // Never reconstruct permission to send by merging partial readings.
    var safetyFields:[String:Double]?

    // Record completed requests only. Reusing the queue or joining another
    // reader does not count as a new request to the service.
    mutating func record(_ source:PhoneCheck.Source,previous:Int64?,issue:PhoneIssue?=nil) {
        let check=PhoneCheck(at:Date(),source:source,changed:issue==nil && previous != queue.last?.at,issue:issue)
        recent=Array(([check]+(recent ?? [])).prefix(12))
    }
    func missed(since previous:Date?) -> Date? {
        guard let previous,let droppedThrough else {return nil}
        let stamp=Date(timeIntervalSince1970:Double(droppedThrough)/1000)
        return stamp>previous ? stamp:nil
    }
    var label:String {
        "phone-" + Data(SHA256.hash(data:Data(("OwnerJournal/1/"+vin).utf8))).base64EncodedString()
    }
    mutating func accept(_ sample:PhoneSample, now:Date) throws {
        try sample.validate(now:now)
        let floor=mileageFloor ?? queue.last(where:{$0.odometer_km != nil})?.odometer_km
        if let km=sample.odometer_km,let floor,km<floor {throw PhoneIssue.delayed}
        var observation=sample
        if let last=queue.last {
            guard sample.checked>=last.checked, sample.at>=last.at else {throw PhoneIssue.delayed}
            if last.at==sample.at {
                let range=sample.range_km ?? last.range_km
                let odometer=sample.odometer_km ?? last.odometer_km
                guard sample.battery_pct==last.battery_pct, last.range_km == nil || last.range_km==range,
                      last.odometer_km == nil || last.odometer_km==odometer else {throw PhoneIssue.temporary}
                // Same-time partial replies may add data, never erase a motion
                // signal. An empty dictionary is a sticky conflict until the next report.
                var fields=last.signals ?? sample.signals
                if var prior=last.signals,let fresh=sample.signals,!prior.isEmpty {
                    if prior.contains(where:{key,value in fresh[key].map{$0 != value} ?? false}) {
                        fields=[:]
                    } else {
                        prior.merge(fresh){old,_ in old}
                        fields=prior
                    }
                }
                if let a=sample.remoteClimate,let b=last.remoteClimate,a != b {fields=[:]}
                let climateConflict=last.climateConflict==true ||
                    (sample.cabin_c != nil && last.cabin_c != nil && sample.cabin_c != last.cabin_c) ||
                    (last.signals?["temperatureUpdateTime"] != nil && sample.signals?["temperatureUpdateTime"] != nil &&
                     last.signals?["temperatureUpdateTime"] != sample.signals?["temperatureUpdateTime"])
                let tyreConflict=last.tyreConflict==true ||
                    (sample.tyres_kpa != nil && last.tyres_kpa != nil && sample.tyres_kpa != last.tyres_kpa)
                observation=PhoneSample(at:sample.at,checked:sample.checked,battery_pct:sample.battery_pct,
                    range_km:range,odometer_km:odometer,tyres_kpa:tyreConflict ? nil:sample.tyres_kpa ?? last.tyres_kpa,
                    cabin_c:climateConflict ? nil:sample.cabin_c ?? last.cabin_c,signals:fields,
                    climateConflict:climateConflict ? true:nil,tyreConflict:tyreConflict ? true:nil,
                    remoteClimate:fields?.isEmpty==true ? nil:sample.remoteClimate ?? last.remoteClimate)
                queue.removeLast()
            } else {
                // Only the latest display details belong in the bounded queue.
                queue[queue.count-1].historicalValues=last.frame.values
                queue[queue.count-1].signals=nil
                queue[queue.count-1].remoteClimate=nil
            }
        }
        safetyFields=sample.signals?.filter { key,_ in
            ["speed","gearAutoStatus","vstdModeStatus","trunkOpenStatus","centralLockingStatus"].contains(key) ||
                key.hasPrefix("doorOpenStatus") || key.hasPrefix("doorLockStatus")
        }
        queue.append(observation)
        mileageFloor=sample.odometer_km ?? floor
        if queue.count>48 {
            droppedThrough=queue[queue.count-49].at
            queue.removeFirst(queue.count-48)
        }
        serverResume=nil
        failures=0;retryAfter = .distantPast;lastFailure=nil;needsLogin=false
    }
    mutating func fail(_ issue:PhoneIssue, now:Date,serverDelay:Int?=nil) {
        failures=min(6,failures+1)
        lastFailure=issue
        if issue == .auth {needsLogin=true}
        let delay:Double = issue == .limited ? 900 : min(300,Double(15 << (failures-1)))
        let serverWait=Double(min(86400,max(0,serverDelay ?? 0)))
        serverResume=serverWait>0 ? now.addingTimeInterval(serverWait):nil
        retryAfter=now.addingTimeInterval(max(delay,serverWait))
    }
    func foregroundInterval(now:Date)->TimeInterval {
        guard let last=queue.last,let f=last.signals,!f.isEmpty else {return 30}
        if (f["speed"] ?? 0)>0 || f["gearAutoStatus"]==3 || f["gearAutoStatus"]==1 ||
            [2,15,16,24,28].contains(f["chargerState"] ?? -1) {return 25}
        guard f["gearAutoStatus"]==0,f["speed"]==0,f["chargerState"]==0,
              f["statusOfChargerConnection"]==0,f["dcDcConnectStatus"]==0,
              let km=last.odometer_km,let prior=queue.dropLast().last,prior.odometer_km==km,
              prior.battery_pct==last.battery_pct,(60_000...5_400_000).contains(last.at-prior.at)
        else {return 30}
        return now.timeIntervalSince(last.point.at)>=1800 ? 90:60
    }
    static let manualSpacing:TimeInterval=8
    static func controlDelay(last:Date,now:Date)->TimeInterval {
        // A fresh pre-command sample cannot confirm the command. Defer one read
        // until the normal manual rate window opens, without resending the action.
        min(manualSpacing,max(0,manualSpacing-now.timeIntervalSince(last)))
    }
    func ready(at now:Date,manual:Bool,networkReturned:Bool=false)->Bool {
        if needsLogin || now<(serverResume ?? .distantPast) {return false}
        if lastFailure == .network && networkReturned {return true}
        if lastFailure != nil {return now>=retryAfter}
        guard let newest=queue.last else {return true}
        return now.timeIntervalSince(newest.point.checked) >= (manual ? Self.manualSpacing : 25)
    }
}

private enum PhoneVault {
    static var query:[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"owner.phone.session.v1", kSecAttrAccount as String:"active",
         kSecAttrSynchronizable as String:false]
    }
    static func load() throws -> PhoneState? {
        var q=query
        q[kSecReturnData as String]=true
        q[kSecMatchLimit as String]=kSecMatchLimitOne
        var out:CFTypeRef?
        let rc=SecItemCopyMatching(q as CFDictionary,&out)
        if rc == errSecItemNotFound {return nil}
        guard rc==errSecSuccess,let data=out as? Data,
              let state=try? PropertyListDecoder().decode(PhoneState.self,from:data),
              (1...48).contains(state.queue.count) else {throw PhoneIssue.storage}
        return state
    }
    static func put(_ state:PhoneState?) throws {
        guard let state else {
            let rc=SecItemDelete(query as CFDictionary)
            guard rc==errSecSuccess || rc==errSecItemNotFound else {throw PhoneIssue.storage}
            return
        }
        let value=[kSecValueData as String:try PropertyListEncoder().encode(state)]
        var rc=SecItemUpdate(query as CFDictionary,value as CFDictionary)
        if rc==errSecItemNotFound {
            var q=query.merging(value){_,new in new}
            q[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            rc=SecItemAdd(q as CFDictionary,nil)
        }
        guard rc==errSecSuccess else {throw PhoneIssue.storage}
    }
}

struct PhoneMarker:Decodable,Sendable {
    let lat:Double
    let lon:Double
    let mars:Bool
    var valid:Bool {
        (3...54).contains(lat) && (72...136).contains(lon) &&
        (lat*1e6).rounded()/1e6==lat && (lon*1e6).rounded()/1e6==lon
    }
}

struct PhoneReply:Decodable, Sendable {
    let status:String
    var pending:[String:String]?
    var session:[String:String]?
    var vins:[String]?
    var reading:PhoneSample?
    var retryAfter:Int?
    var reason:String?
    var ticket:String?
    var marker:PhoneMarker?
    func check() throws {
        if status != "ok" { throw PhoneIssue(rawValue:status) ?? .temporary }
    }
}

private enum PhoneRuntime {
    static let worker=DispatchQueue(label:"owner.phone.client",qos:.userInitiated)
    static func call(_ object:[String:Any],ownerExpiry:Date?=nil) async throws -> PhoneReply {
        let data=try JSONSerialization.data(withJSONObject:object)
        let exchange=PhoneExchange()
        let response:Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { c in
                worker.async { autoreleasepool {
                    if let ownerExpiry {
                        c.resume(returning:exchange.performOwnerRequest(data,expires:ownerExpiry))
                    } else {c.resume(returning:exchange.performRequest(data))}
                } }
            }
        } onCancel:{exchange.cancel()}
        guard let response, let reply=try? JSONDecoder().decode(PhoneReply.self,from:response)
        else { throw PhoneIssue.runtime }
        return reply
    }
}

actor PhoneFeed {
    static let shared=PhoneFeed()
    nonisolated static var available:Bool {
        Bundle.main.url(forResource:"phone_client",withExtension:"py",subdirectory:"app") != nil
    }
    private var working=false
    private var preparedControl:UUID?
    private var activeRead:Task<PhoneState, Error>?
    private var readers=Set<UUID>()
    private var pending:[String:String]?
    private var choice:([String:String],[String])?
    private var loginExpiry=Date.distantPast
    private var loginID=UUID()
    private var expiryTask:Task<Void,Never>?
    private var prior:PhoneState?
    private var provisional:Bool {newBinding != nil}
    private var newBinding:UUID?
    private static let smsStamp="phone.lastSMS"
    private static let limitedStamp="phone.pause"
    nonisolated static var serviceAllowedAt:Date {
        Date(timeIntervalSince1970:UserDefaults.standard.double(forKey:limitedStamp))
    }
    nonisolated static var smsAllowedAt:Date {
        let defaults=UserDefaults.standard
        return Date(timeIntervalSince1970:max(defaults.double(forKey:Self.smsStamp)+60,defaults.double(forKey:Self.limitedStamp)))
    }
    private func ensureAvailable() throws {
        guard !working && !provisional && activeRead==nil else {throw PhoneIssue.busy}
        if UserDefaults.standard.double(forKey:Self.limitedStamp)>Date().timeIntervalSince1970 {throw PhoneIssue.limited}
    }
    func cancelLogin() {
        preparedControl=nil
        expiryTask?.cancel();expiryTask=nil
        loginID=UUID();pending=nil;choice=nil;loginExpiry = .distantPast
    }
    private func request(_ obj:[String:Any],ownerExpiry:Date?=nil) async throws -> PhoneReply {
        try Task.checkCancellation()
        let result=try await PhoneRuntime.call(obj,ownerExpiry:ownerExpiry)
        let delay=min(86400,max(0,result.retryAfter ?? 0))
        if result.status=="limited" || (result.status=="temporary" && delay>0) {
            let wait=result.status=="limited" ? max(900,delay):delay
            UserDefaults.standard.set(Date().timeIntervalSince1970+Double(wait),forKey:Self.limitedStamp)
        }
        return result
    }
    func sms(_ number:String) async throws -> Date {
        guard number.range(of:#"^1[0-9]{10}$"#,options:.regularExpression) != nil else {throw PhoneIssue.invalid}
        try ensureAvailable()
        let now=Date().timeIntervalSince1970
        guard now-UserDefaults.standard.double(forKey:Self.smsStamp)>=60 else {throw PhoneIssue.sms}
        try Task.checkCancellation()
        cancelLogin()
        let id=loginID
        UserDefaults.standard.set(now,forKey:Self.smsStamp)
        working=true;defer {working=false}
        let result=try await request(["op":"sms","number":number])
        try Task.checkCancellation()
        try result.check()
        guard loginID==id,let next=result.pending else {throw PhoneIssue.invalid}
        pending=next;loginExpiry=Date().addingTimeInterval(300)
        expiryTask=Task {
            do {try await Task.sleep(for:.seconds(300))} catch {return}
            if loginID==id {cancelLogin()}
        }
        return loginExpiry
    }
    func login(_ code:String) async throws -> [String] {
        try ensureAvailable()
        guard let pending,loginExpiry>Date() else {throw PhoneIssue.expired}
        guard code.range(of:#"^[0-9]{4,8}$"#,options:.regularExpression) != nil
        else {throw PhoneIssue.invalid}
        working=true;defer{working=false}
        let id=loginID
        let result=try await request(["op":"login","pending":pending,"code":code])
        try Task.checkCancellation()
        try result.check()
        guard id==loginID,loginExpiry>Date() else {throw PhoneIssue.expired}
        guard let tokens=result.session,let vins=result.vins,!vins.isEmpty else {throw PhoneIssue.empty}
        self.pending=nil
        choice=(tokens,vins)
        return vins.map {String($0.suffix(6))}
    }
    func select(_ index:Int,expected:SyncedVehicle?) async throws -> PhoneState {
        try ensureAvailable()
        guard let (tokens,vins)=choice,loginExpiry>Date() else {throw PhoneIssue.expired}
        guard vins.indices.contains(index) else {throw PhoneIssue.invalid}
        let old=try PhoneVault.load()
        var next=PhoneState(vin:vins[index],session:tokens)
        guard (expected==nil || expected?.vehicle==next.label),old==nil || old?.vin==next.vin else {throw PhoneIssue.different}
        let id=loginID
        working=true;defer {working=false}
        let started=ProcessInfo.processInfo.systemUptime
        let reply=try await request(["op":"read","session":tokens,"vin":next.vin])
        next.lastDurationMS=Int(max(0,ProcessInfo.processInfo.systemUptime-started)*1000)
        try Task.checkCancellation()
        guard id==loginID,loginExpiry>Date() else {throw PhoneIssue.expired}
        if let session=reply.session {choice=(session,vins);next.session=session}
        switch (reply.status,reply.reason) {
        case ("temporary","battery"):throw PhoneIssue.battery
        case ("temporary","timestamp"):throw PhoneIssue.timestamp
        case ("auth","identity"):throw PhoneIssue.identity
        default:try reply.check()
        }
        guard var sample=reply.reading else {throw PhoneIssue.temporary}
        if old==nil {try sample.reconcileDisplay(with:expected?.readings.last)}
        next.queue=old?.queue ?? []
        next.mileageFloor=old?.mileageFloor
        next.droppedThrough=old?.droppedThrough
        try next.accept(sample,now:Date())
        next.record(.login,previous:old?.queue.last?.at)
        try PhoneVault.put(next)
        prior=old;newBinding=next.binding
        return next
    }
    func confirm(_ success:Bool) throws {
        guard let id=newBinding else {return}
        defer {prior=nil;newBinding=nil}
        if success {
            UserDefaults.standard.set(id.uuidString,forKey:PhoneState.receipt)
            cancelLogin()
        } else {try PhoneVault.put(prior)}
    }
    func unlink() async throws {
        guard !working && !provisional else {throw PhoneIssue.busy}
        working=true;defer {working=false}
        if let current=activeRead {
            current.cancel()
            _=await current.result
        }
        UserDefaults.standard.removeObject(forKey:PhoneState.receipt)
        cancelLogin()
        try PhoneVault.put(nil)
    }
    func snapshot() throws -> PhoneState? {try PhoneVault.load()}

    func fetch(manual:Bool,networkReturned:Bool=false,source:PhoneCheck.Source?=nil) async throws -> PhoneState? {
        // A just-expired background request may still be saving a rotated session.
        if let previous=activeRead,previous.isCancelled {_ = await previous.result}
        try Task.checkCancellation()
        guard let state=try PhoneVault.load() else {return nil}
        guard state.authorized else {throw PhoneIssue.different}
        if state.needsLogin {throw PhoneIssue.auth}
        if let activeRead {return try await join(activeRead)}
        guard state.ready(at:Date(),manual:manual,networkReturned:networkReturned) else {
            if let issue=state.lastFailure {throw issue}
            return state
        }
        try ensureAvailable()
        let origin=source ?? (networkReturned ? .reconnect : manual ? .manual : .foreground)
        let task=Task {try await read(state,source:origin)}
        activeRead=task
        return try await join(task)
    }

    // Foreground, personal automation and BGAppRefresh share one request.
    // Cancelling one caller must not abort a read that another caller still needs.
    private func join(_ task:Task<PhoneState,Error>) async throws -> PhoneState {
        let reader=UUID()
        readers.insert(reader)
        return try await withTaskCancellationHandler {
            let result=await task.result
            try Task.checkCancellation()
            let state=try result.get()
            guard state.authorized else {throw PhoneIssue.different}
            return state
        } onCancel:{
            Task {await self.cancelReader(reader)}
        }
    }

    private func cancelReader(_ reader:UUID) {
        if readers.remove(reader) != nil && readers.isEmpty {activeRead?.cancel()}
    }

    // No point lives on the actor, in PhoneState, the keychain or the journal.
    func position(label:String) async throws -> (PhoneState,VehiclePoint?) {
        if let activeRead {_ = try await join(activeRead)}
        try Task.checkCancellation()
        try ensureAvailable()
        guard let state=try PhoneVault.load(),state.authorized,state.label==label,
              !state.needsLogin,state.ready(at:Date(),manual:true) else {throw VehicleLinkError.expired}
        working=true
        defer {working=false}
        var marker:PhoneMarker?
        let updated=try await read(state,source:.manual,receive:{marker=$0})
        try Task.checkCancellation()
        guard updated.authorized,let last=updated.queue.last?.point,
              last.at<=last.checked,last.checked<=Date() else {throw VehicleLinkError.invalid}
        guard let marker,marker.valid else {return (updated,nil)}
        return (updated,VehiclePoint(at:last.at,checked:last.checked,lat:marker.lat,lon:marker.lon,mars:marker.mars))
    }

    private func read(_ initial:PhoneState,source:PhoneCheck.Source,receive:((PhoneMarker)->Void)?=nil) async throws -> PhoneState {
        defer {activeRead=nil;readers.removeAll()}
        try Task.checkCancellation()
        var state=initial
        let started=ProcessInfo.processInfo.systemUptime
        var serverDelay:Int?
        do {
            var fields:[String:Any]=["op":"read","vin":state.vin,"session":state.session]
            if receive != nil {fields["includePosition"]=true}
            let reply=try await request(fields)
            serverDelay=reply.retryAfter
            if let session=reply.session {state.session=session}
            try reply.check()
            guard let sample=reply.reading else {throw PhoneIssue.temporary}
            try state.accept(sample,now:Date())
            if let marker=reply.marker {receive?(marker)}
            state.record(source,previous:initial.queue.last?.at)
            state.lastDurationMS=Int(max(0,ProcessInfo.processInfo.systemUptime-started)*1000)
        } catch {
            if !Task.isCancelled || serverDelay != nil || (error as? PhoneIssue) == .limited || (error as? PhoneIssue) == .auth {
                let issue=error as? PhoneIssue ?? .temporary
                state.fail(issue,now:Date(),serverDelay:serverDelay)
                state.record(source,previous:initial.queue.last?.at,issue:issue)
            }
            try PhoneVault.put(state)
            throw error
        }
        try PhoneVault.put(state)
        return state
    }
}

extension PhoneState {
    func batch(since start:Date?) throws -> OwnerBatch {
        guard let latest=queue.last else {throw PhoneIssue.temporary}
        let points=queue.map(\.point).filter{$0.at >= (start ?? .distantPast)}
        guard !points.isEmpty else {throw PhoneIssue.delayed}
        return OwnerBatch(vehicle:label,issued:latest.point.checked,readings:points,tyres:latest.tyres_kpa,cabin:latest.cabin_c,signals:latest.signals,
                          remoteClimate:latest.remoteClimate,frames:queue.filter{$0.point.at >= (start ?? .distantPast)}.map(\.frame))
    }
}

#if os(iOS)
// The only writer takes a one-use approval minted by the native confirmation UI.
// No command, target identity or result ticket is written to disk or delivered to JS.
extension PhoneFeed {
    func review(_ action:OwnerAction,label:String,reported:Date,revision:Int) throws -> OwnerReview {
        try ensureAvailable()
        guard let state=try PhoneVault.load(),state.authorized,state.label==label,
              state.queue.last?.point.at==reported else {throw OwnerIssue.expired}
        let review=try OwnerReview(action,state:state,revision:revision,now:Date())
        preparedControl=review.id
        return review
    }

    func send(_ approval:OwnerApproval) async throws -> PhoneReply {
        let review=approval.review
        guard preparedControl==review.id else {throw OwnerIssue.expired}
        preparedControl=nil
        // Do not queue an authenticated write behind a slow background read.
        try ensureAvailable()
        guard let state=try PhoneVault.load(),state.authorized else {throw OwnerIssue.connect}
        try review.check(state,now:Date())
        try Task.checkCancellation()
        working=true
        defer {working=false}
        // From here on, a transport error never proves the command was not sent.
        do {
            var fields:[String:Any]=["vin":state.vin,"session":state.session,"send":review.action.rawValue]
            if let climate=review.climate {
                fields["halfDegrees"]=climate.halfDegrees
                fields["minutes"]=climate.minutes
            }
            return try await request(fields,ownerExpiry:min(review.expires,Date().addingTimeInterval(5)))
        } catch {return PhoneReply(status:"unknown")}
    }

    func verdict(_ ticket:String,review:OwnerReview,until:Date) async throws -> PhoneReply {
        try ensureAvailable()
        guard until>Date(),let state=try PhoneVault.load(),state.authorized,
              state.binding==review.binding,!state.needsLogin else {throw OwnerIssue.expired}
        working=true
        defer {working=false}
        return try await request(["vin":state.vin,"session":state.session,"ticket":ticket],ownerExpiry:until)
    }
}
#endif
