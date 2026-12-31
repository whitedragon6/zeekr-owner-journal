import SwiftUI

struct PhoneSetup: View {
    @ObservedObject var store: DriveStore
    let spec: VehicleSpec?
    @Binding var expiresAt:Date?
    let saved: (Bool) -> Void
    @AppStorage("phone.bg.unavailable") private var backgroundUnavailable=false
    private var backgroundWarning:String? {
        if ProcessInfo.processInfo.isLowPowerModeEnabled {return "低电量模式会限制后台刷新。打开 App 时仍会检查。"}
        if UIApplication.shared.backgroundRefreshStatus != .available {return "系统未允许后台刷新，请检查「设置 → 通用 → 后台 App 刷新」。"}
        return backgroundUnavailable ? "上次后台任务未排入系统。回到前台仍会检查。":nil
    }
    @State private var mobile = ""
    @State private var verification = ""
    @State private var loginTask: Task<Void, Never>?
    private var sent: Bool { expiresAt != nil }
    @State private var confirmSMS = false
    @State private var disconnect = false

    private var normalized:String {mainlandMobile(mobile) ?? ""}
    private var validNumber:Bool {!normalized.isEmpty}
    private var validCode: Bool {
        verification.range(of: #"^[0-9]{4,8}$"#, options: .regularExpression) != nil
    }

    private var paused:Bool {store.phoneLinked && !store.connected && !store.phoneNeedsLogin}
    var body: some View {
        if store.phoneLinked && !sent && store.phoneChoices.isEmpty {
            Section {
                Label(store.phoneNeedsLogin ? "请重新登录原副账号" : store.connected ? "手机直连" : "直连已暂停", systemImage: "iphone")
                    .font(.headline)
                SyncTimes(store: store)
            } header: { Text("同步状态") } footer: {
                if store.connected && !store.phoneNeedsLogin {
                    Text(backgroundWarning ?? "后台刷新由 iOS 安排，可能漏记。可在快捷指令的个人自动化中添加「手机刷新车况」，按需补采。")
                }
            }
        }
        if !store.phoneAvailable {
            Section { Text("此版本未包含手机直连组件。请使用支持直连的版本。") }
        } else if !store.phoneLinked || store.phoneNeedsLogin {
            if !store.phoneChoices.isEmpty {
                vehicles.task(id:expiresAt) {await expireLogin()}
            } else if loginTask != nil {
                Section {
                    ProgressView(sent ? "正在验证并获取车辆…":"正在申请短信…")
                    Button("取消本次登录", role: .cancel) { reset() }
                } footer: { Text("已发出的短信无法撤回。取消后不会自动重试。") }
            } else {
                account.task(id:expiresAt) {await expireLogin()}
            }
        }
        if store.phoneLinked && !sent && store.phoneChoices.isEmpty {
            Section {
                if paused {
                    Button("重新读取本机会话") {Task{await store.refreshOwner(cacheOnly:true)}}.disabled(store.syncing)
                }
                Button(paused ? "清除旧会话并重新登录":"断开手机直连", role: .destructive) { disconnect = true }.disabled(store.syncing)
            } footer: {
                Text(paused ? "当前安装无法核对旧会话。确认清除后回到登录页，不会自动发短信。已保存的历史不会删除。":"移除这台手机上的登录会话，保留已同步的记录。")
            }
            .confirmationDialog(paused ? "清除本机的旧登录会话？":"断开这台手机的直连？", isPresented: $disconnect, titleVisibility: .visible) {
                Button(paused ? "清除旧会话":"断开直连", role: .destructive) {
                    reset()
                    Task { await store.unlinkPhone() }
                }
            }
        }
    }

    @State private var selected:Int?
    @State private var failure:String?
    @State private var retryAt=Date.distantPast
    @FocusState private var codeFocused:Bool

    private var chosen:Int? {store.phoneChoices.count == 1 ? 0:selected}

    @ViewBuilder private var problem:some View {
        if let failure {
            Label {
                Text(failure).foregroundStyle(.primary)
            } icon:{
                Image(systemName:"exclamationmark.circle.fill").foregroundStyle(.orange)
            }.font(.subheadline)
                .fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("direct.problem")
        }
    }

    private var account: some View {
        Section {
            if sent {
                LabeledContent("短信已申请",value:"尾号 "+normalized.suffix(4)).privacySensitive()
                SecureField("短信验证码",text:$verification)
                    .textContentType(.oneTimeCode).keyboardType(.numberPad)
                    .privacySensitive().focused($codeFocused)
                    .accessibilityIdentifier("direct.code")
                problem
                Button {
                    guard spec != nil,validCode,loginTask==nil,!store.syncing else {return}
                    let code=verification
                    verification="";failure=nil;codeFocused=false
                    loginTask=Task {
                        defer {loginTask=nil}
                        do {
                            try await store.loginPhone(code)
                        } catch {handle(error,step:"短信验证")}
                    }
                } label:{
                    Text("验证并获取车辆").frame(maxWidth:.infinity,minHeight:32).font(.headline)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(spec == nil || !validCode)
                    .accessibilityIdentifier("direct.login")
                Button("返回修改号码"){reset()}
            } else {
                SecureField("中国大陆手机号",text:$mobile)
                    .keyboardType(.numberPad).textContentType(.telephoneNumber)
                    .privacySensitive().accessibilityIdentifier("direct.mobile")
                problem
            }
            TimelineView(.periodic(from:.now,by:1)) { tick in
                let wait=max(0,Int(ceil(store.phoneSMSAllowedAt.timeIntervalSince(tick.date))))
                let title=wait>=120 ? "还需等待 \(wait/60) 分 \(wait%60) 秒":wait>0 ? "\(wait) 秒后可重新申请":sent ? "重新申请一次短信":"获取短信验证码"
                Group {
                    if sent {
                        Button(title){confirmSMS=true}
                    } else {
                        Button {confirmSMS=true} label:{
                            Text(title).frame(maxWidth:.infinity,minHeight:32).font(.headline)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                    }
                }.monospacedDigit().disabled(!validNumber || spec == nil || wait>0)
                    .accessibilityIdentifier("direct.sms")
            }
            if spec==nil {
                Text("先填写车型和标称电池容量。").font(.footnote).foregroundStyle(.secondary)
            }
        } header:{
            Text(sent ? "第 2 步 · 验证短信":"第 1 步 · 使用分享副账号")
        } footer:{
            if sent {
                Text("验证后请核对车辆并点「确认并连接」。短信申请后 5 分钟内有效。")
            } else {
                Text("请先在极氪 App 接受车辆分享。若 Mac 正用同一账号，请先暂停采集。非官方接入可能导致同号退出或受限。会话仅存本机钥匙串，重启首次解锁后可在后台只读。车控需逐次确认，可在「全部车控」开启身份验证。")
            }
        }
        .disabled(store.syncing)
        .confirmationDialog("向尾号 \(normalized.suffix(4)) 的副账号申请一次验证码？",
                            isPresented:$confirmSMS,titleVisibility:.visible) {
            Button("确认申请短信") {
                guard validNumber,spec != nil,loginTask == nil,!store.syncing,Date()>=store.phoneSMSAllowedAt else {return}
                expiresAt=nil;verification="";failure=nil
                let number=normalized
                loginTask=Task {
                    defer {loginTask=nil}
                    do {
                        let deadline=try await store.sendPhoneSMS(number)
                        try Task.checkCancellation()
                        expiresAt=deadline
                    } catch {handle(error,step:"短信申请")}
                }
            }
        }
    }

    private var vehicles:some View {
        Section {
            VStack(alignment:.leading,spacing:8) {
                Label("账号已验证 · 车辆待连接",systemImage:"checkmark.circle.fill").foregroundStyle(.secondary)
                    .font(.subheadline.weight(.semibold))
                Text("请确认车辆").font(.title3.bold())
                Text(store.phoneChoices.count==1 ? "请与极氪 App 核对车架号末六位，再点下方按钮。":"请选择本次连接的车辆，再点下方按钮。")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.padding(.vertical,5)
            if let spec {
                LabeledContent("我的车",value:spec.model+" · "+spec.amount+" kWh")
            }
            if store.phoneChoices.count==1,let suffix=store.phoneChoices.first {
                LabeledContent("车架号末六位") {
                    Text(suffix).font(.title3.monospacedDigit().weight(.semibold)).privacySensitive()
                }.accessibilityIdentifier("direct.single")
            } else {
                ForEach(Array(store.phoneChoices.enumerated()),id:\.offset) { index,suffix in
                    Button {
                        if selected != index {selected=index;failure=nil}
                    } label:{
                        HStack {
                            Image(systemName:selected==index ? "checkmark.circle.fill":"circle")
                                .foregroundStyle(selected==index ? Color.accentColor:Color.secondary)
                            Text("车架号末六位").foregroundStyle(.primary)
                            Spacer()
                            Text(suffix).font(.headline.monospacedDigit()).privacySensitive()
                        }.frame(minHeight:44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("direct.choice.\(index)")
                        .accessibilityAddTraits(selected==index ? .isSelected:[])
                        .disabled(loginTask != nil || store.syncing)
                }
            }
            problem
            TimelineView(.periodic(from:.now,by:1)) { tick in
                let wait=max(0,Int(ceil(retryAt.timeIntervalSince(tick.date))))
                let reading=loginTask != nil
                Button {connect()} label:{
                    HStack {
                        if reading {ProgressView().tint(.white)}
                        Text(reading ? "正在读取首次车况…" : wait>0 ? "\(wait) 秒后可重试" :
                            chosen==nil ? "请先选择车辆" : failure==nil ? "确认并连接":"重新读取车况")
                    }.frame(maxWidth:.infinity,minHeight:32).font(.headline)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(spec==nil || chosen==nil || reading || store.syncing || wait>0 || tick.date >= (expiresAt ?? .distantPast))
                    .accessibilityIdentifier("direct.confirm")
            }
            Button("返回重新登录") {reset()}.disabled(loginTask != nil || store.syncing)
        } header:{Text("第 3 步 · 连接我的车")}
          footer:{Text("确认后只读取车况，不会操作车辆。已有记录请选择原车。")}
    }

    private func connect() {
        guard let index=chosen,let spec,loginTask==nil,!store.syncing,Date()>=retryAt else {return}
        let first=store.isDemo
        failure=nil
        loginTask=Task {
            defer {loginTask=nil}
            do {
                try await store.selectPhoneVehicle(index,spec:spec)
                mobile="";verification="";expiresAt=nil
                saved(first)
            } catch {handle(error,step:"读取车况")}
        }
    }

    private func handle(_ error:Error,step:String) {
        guard !Task.isCancelled else {return}
        let issue:PhoneIssue
        switch error {
        case let value as PhoneIssue: issue=value
        case OwnerFeed.Issue.different: issue = .different
        case OwnerFeed.Issue.damaged: issue = .history
        case OwnerFeed.Issue.clock: issue = .delayed
        case OwnerFeed.Issue.paired:
            failure="已配对 Mac，请先断开 Mac 同步。";return
        case OwnerFeed.Issue.keychain: issue = .storage
        default: issue = .save
        }
        let limit=PhoneFeed.serviceAllowedAt
        let now=Date()
        let reading = !store.phoneChoices.isEmpty
        let retry=max(limit,reading && issue != .different ? now.addingTimeInterval(8):now)
        let willExpire=expiresAt.map{retry >= $0} ?? false
        let restart = issue == .auth || issue == .expired || issue == .empty ||
            (issue == .different && store.phoneChoices.count==1) ||
            (reading && (issue == .invalid || issue == .rejected)) ||
            willExpire
        if restart {clearLogin()}
        else {
            if issue == .different || issue == .identity {selected=nil}
            retryAt=retry
        }
        if limit>now {
            let time=limit.formatted(date:Calendar.current.isDateInToday(limit) ? .omitted:.numeric,time:.standard)
            failure=(issue == .limited ? "服务限频":"服务暂不可用")+"，请在 "+time+" 后"+(restart ? "重新登录。":"再试。")
        } else if issue == .auth {
            failure="登录会话已失效，请用原副账号重新登录。"
        } else if issue == .expired || willExpire {
            failure="本次验证已过期或即将过期，请重新获取验证码。"
        } else if reading && issue == .network {
            failure="读取超时或网络不可用。检查网络后重试，无需重新收短信。"
        } else if reading && issue == .temporary {
            failure="未收到有效车况。请在极氪 App 核对车辆是否有新上报。"
        } else if issue == .invalid || issue == .rejected {
            failure=reading ? "本次登录无法读取车况，请用原副账号重新登录。":"验证未通过，请检查手机号和验证码。"
        } else if issue == .battery || issue == .timestamp || issue == .different || issue == .identity {
            failure=issue.errorDescription
        } else {
            let name=issue == .save || issue == .storage ? "本机保存":step
            failure=name+"未完成 · "+(issue.errorDescription ?? "请稍后重试。")
        }
    }

    private func expireLogin() async {
        guard let deadline=expiresAt else {return}
        do {try await Task.sleep(for:.seconds(max(0,deadline.timeIntervalSinceNow)))}
        catch {return}
        guard !Task.isCancelled,expiresAt==deadline,loginTask==nil else {return}
        clearLogin()
        failure=PhoneIssue.expired.errorDescription
    }

    private func clearLogin() {
        verification="";selected=nil;expiresAt=nil;retryAt = .distantPast
        store.cancelPhoneLogin()
    }

    private func reset() {
        loginTask?.cancel()
        mobile="";failure=nil
        clearLogin()
    }
}

struct PhoneChecks:View {
    let entries:[PhoneCheck]
    let gap:Date?

    private func source(_ item:PhoneCheck.Source)->String {
        switch item {
        case .login: "首次连接"
        case .foreground: "前台"
        case .manual: "手动刷新"
        case .background: "系统后台"
        case .shortcut: "快捷指令"
        case .control: "车控核对"
        case .reconnect: "网络恢复"
        }
    }
    private func result(_ entry:PhoneCheck)->String {
        switch entry.issue {
        case .none: entry.changed ? "新上报":"上报未变"
        case .network: "网络异常"
        case .limited: "服务限频"
        case .auth: "登录失效"
        case .delayed: "返回旧数据"
        default: "未取得有效车况"
        }
    }
    var body:some View {
        if let gap {
            Label("截至 "+gap.formatted(.dateTime.month().day().hour().minute())+"，部分后台读数超出了 48 条缓存。历史有缺口。",systemImage:"clock.badge.exclamationmark")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if !entries.isEmpty {
            DisclosureGroup {
                ForEach(Array(entries.enumerated()),id:\.offset) { _,entry in
                    LabeledContent {
                        Text(result(entry)).foregroundStyle(entry.issue==nil ? Color.secondary:.orange)
                    } label:{
                        VStack(alignment:.leading) {
                            Text(source(entry.source))
                            Text(entry.at.formatted(.dateTime.month().day().hour().minute().second())).font(.caption).foregroundStyle(.secondary)
                        }
                    }.font(.subheadline).monospacedDigit()
                }
                Text("只记最近 12 次实际查询。多处同时刷新只记一次，读缓存不计入。").font(.footnote).foregroundStyle(.secondary)
            } label: {
                Label("最近查询",systemImage:"clock.arrow.circlepath")
            }
            .accessibilityIdentifier("direct.checks")
        }
    }
}
