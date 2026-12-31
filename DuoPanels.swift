import SwiftUI
import Charts

extension View {
    func duoCard(_ tint:Color = .clear)->some View {
        self.frame(maxWidth:.infinity,alignment:.leading)
            .padding(17)
            .background(tint.opacity(0.12),in:RoundedRectangle(cornerRadius:25))
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:25))
            .overlay{RoundedRectangle(cornerRadius:25).stroke(.white.opacity(0.23),lineWidth:0.75)}
    }
    @ViewBuilder func duoCapsule()->some View {
        if #available(iOS 26,*) {self.glassEffect(.regular.interactive(),in:Capsule())}
        else {self.background(.regularMaterial,in:Capsule())}
    }
}

struct DuoPartPanel:View {
    let part:DuoPart
    let signals:DuoSignals
    let close:()->Void
    var tyresOnCar=false
    private var annotated:Bool {
        part == .tyres && tyresOnCar && signals.tyres.count==4 &&
        signals.tyres.allSatisfy{$0.map{(100...500).contains($0)}==true}
    }
    private var nowText:String {
        signals.statusAt?.formatted(.dateTime.month().day().hour().minute()) ?? "暂无上报时间"
    }
    private var pairs:[(String,String)] {
        let positions=["左前","右前","左后","右后"]
        let unknown="待确认"
        switch part {
        case .tyres:
            return positions.indices.map { i in
                (positions[i],signals.tyres[i].map {String(Int($0.rounded()))+" kPa"} ?? "未提供")
            }
        case .windows:
            return positions.indices.map { i in
                (positions[i],signals.windows[i].map {$0 ? "未关严":"已关闭"} ?? unknown)
            }
        case .lock:
            return [("车门",signals.lockInferred ? "推测已锁" : signals.locked.map {$0 ? "已锁":"未锁"} ?? unknown)]
        case .trunk:
            return [("后备箱",signals.trunkOpen.map {$0 ? "已开启":"已关闭"} ?? unknown)]
        case .charge:
            return [("充电枪",signals.plugged.map {$0 ? "已连接":"未连接"} ?? unknown)]
        case .cabin:
            return [("车内温度",signals.cabin.map {String(format:"%.1f °C",$0)} ?? "未提供")]
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:13){
            HStack {
                Label(part.rawValue,systemImage:part.symbol).font(.headline)
                Spacer()
                if annotated {
                    VStack(alignment:.trailing,spacing:2) {
                        if let note=signals.note {Text(note)}
                        if signals.statusAt != nil {Text(nowText)}
                    }.font(.caption).foregroundStyle(.secondary)
                }
                Button(action:close){Image(systemName:"xmark.circle.fill").font(.title2)
                    .foregroundStyle(.secondary).frame(width:44,height:44)}
                    .accessibilityLabel("收起部位详情").accessibilityIdentifier("duo.closePart")
            }
            if !annotated {
                if pairs.count==4 {
                    LazyVGrid(columns:[GridItem(.flexible()),GridItem(.flexible())],alignment:.leading,spacing:14){
                        ForEach(pairs,id:\.0){entry in
                            VStack(alignment:.leading,spacing:5){
                                Text(entry.0).font(.footnote).foregroundStyle(.secondary)
                                Text(entry.1).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                            }.accessibilityElement(children:.combine)
                        }
                    }
                } else {
                    ForEach(pairs,id:\.0){entry in
                        LabeledContent(entry.0,value:entry.1).font(.body.weight(.medium))
                    }
                }
                if let note=signals.note {Text(note).font(.footnote).foregroundStyle(.secondary)}
                if signals.statusAt != nil || signals.note == nil {Text(nowText).font(.caption).foregroundStyle(.secondary)}
            }
        }.duoCard()
    }
}

struct LiveChargeTime: View {
    let signals: DuoSignals
    let capacity:Double
    let segment: ChargingObservation.Segment?
    var compact=false

    private func duration(_ minutes: Int) -> String {
        if minutes < 1 { return "不足 1 分钟" }
        return minutes < 60 ? "\(minutes) 分钟" : "\(minutes / 60) 小时" + (minutes % 60 > 0 ? " \(minutes % 60) 分" : "")
    }

    private func time(_ date: Date) -> String {
        let hour = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
        let style = Calendar.current.isDateInToday(date) ? hour : hour.month().day()
        return date.formatted(style.locale(Locale(identifier: "zh_CN")))
    }

    var body: some View {
        if signals.isCharging, let stamp = signals.statusAt {
            TimelineView(.periodic(from: .now, by: 5)) { tick in
                VStack(alignment: .leading, spacing: 7) {
                    switch ChargeClock(at: stamp, minutes: signals.remainingMinutes, now: tick.date) {
                    case .counting(let minutes, let end):
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text("预计还需 " + duration(minutes)).font(.headline)
                                Spacer(minLength: 6)
                                Text("· "+time(end)+" 结束").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                            }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading) {
                                Text("预计还需 " + duration(minutes)).font(.headline)
                                Text("预计 " + time(end) + " 结束").font(.subheadline)
                            }
                        }.accessibilityIdentifier("charging.countdown")
                    case .historical:
                        Text("超过 3 分钟未更新，暂停倒计时").foregroundStyle(.orange)
                    case .awaitingReport:
                        Text("预计结束时间已过，等待新上报").foregroundStyle(.orange)
                    case .missing:
                        Text("剩余时间待更新").foregroundStyle(.secondary)
                    }
                    if !compact {
                        if let segment, segment.end == stamp {
                            let observed = duration(Int(segment.seconds / 60))
                            Text("已观测 " + observed + " · 净增约 " + segment.nominalKWh(capacity).formatted(.number.precision(.fractionLength(0...1))) + " kWh")
                                .accessibilityIdentifier("charging.observed")
                        } else {
                            Text("等待下一次连续上报").foregroundStyle(.secondary)
                        }
                        Text(time(stamp) + " 上报" + (signals.remainingMinutes.map { " · 当时剩余 " + duration($0) } ?? ""))
                            .font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("charging.report")
                    }
                }.font(.subheadline).monospacedDigit()
            }
        }
    }
}

struct DuoChargeCard: View {
    let signals: DuoSignals
    let capacity:Double
    let frames: [TelemetryFrame]
    let battery: String
    var close:(()->Void)?=nil
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { scheme == .dark ? Color(red:0.38,green:0.94,blue:0.83) : Color(red:0.0,green:0.35,blue:0.33) }
    var body: some View {
        let segment = signals.statusAt.flatMap { ChargingObservation.current(frames, at: $0) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                let older = signals.statusAt.map { Date().timeIntervalSince($0) > 180 } ?? false
                let mode = (frames.last?["dcDcConnectStatus"] ?? 0) > 0 ? "直流" : "交流"
                Label(signals.isCharging ? (older ? "上报时充电中" : mode + "充电中") : "已接充电枪", systemImage: "bolt.fill")
                    .foregroundStyle(accent).font(.headline)
                Spacer()
                if let close {
                    Button(action:close){Image(systemName:"xmark.circle.fill").font(.title2)
                        .frame(width:44,height:44).contentShape(Rectangle())}
                        .foregroundStyle(.secondary).accessibilityLabel("收起充电详情")
                        .accessibilityIdentifier("duo.closePart")
                } else {Text(battery).font(.title2.bold())}
            }
            if signals.isCharging {
                LiveChargeTime(signals:signals,capacity:capacity,segment:segment)
                if let kw = signals.powerKW {
                    Label("上报功率估算 " + String(format: "%.1f kW",kw), systemImage: "bolt.horizontal.fill")
                        .foregroundStyle(accent).font(.subheadline.weight(.medium)).accessibilityIdentifier("charging.power")
                } else {
                    Text("充电功率未提供").font(.footnote).foregroundStyle(.secondary)
                }
                if let segment, segment.gain > 0 {
                    Chart {
                        PointMark(x: .value("上报",segment.start), y: .value("电量",segment.initial))
                            .symbolSize(16).foregroundStyle(accent)
                        ForEach(segment.updates.suffix(360), id: \.at) { item in
                            PointMark(x: .value("上报",item.at), y: .value("电量",item.soc))
                                .symbolSize(16).foregroundStyle(accent)
                        }
                    }.chartYScale(domain: max(0, segment.initial - 3)...min(100, segment.final + 3))
                    .chartYAxis(.hidden).chartXAxis(.hidden).frame(height: 44)
                    Text("本段电量 " + segment.initial.formatted() + "% → " + segment.final.formatted() + "%")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("等待明确的充电上报").font(.subheadline).foregroundStyle(.secondary)
            }
        }.duoCard(.teal).accessibilityElement(children:.contain).accessibilityIdentifier("duo.charge")
    }
}

struct ArrivalReserve:View {
    @Binding var reserve:Double
    var body:some View {
        VStack(spacing:6) {
            LabeledContent("到达预留",value:reserve.formatted(.number.precision(.fractionLength(0...2)))+"%")
            Slider(value:$reserve,in:0...100,step:1).tint(.teal)
                .accessibilityLabel("到达预留").accessibilityValue(reserve.formatted(.number.precision(.fractionLength(0...2)))+"%")
                .accessibilityIdentifier("duo.reserve")
        }
    }
}

struct DuoMonthCard:View {
    @ObservedObject var store:DriveStore
    let now:Date
    let history:()->Void
    private var series:[Double?] {
        var cal=Calendar(identifier:.gregorian)
        cal.timeZone=TimeZone(identifier:"Asia/Shanghai")!
        let today=cal.startOfDay(for:now)
        var sums=[Double?](repeating:nil,count:14)
        let first=cal.date(byAdding:.day,value:-13,to:today)!
        var last:CarReading?
        for item in store.journey.points.reversed() {
            if item.at<first {break}
            defer {last=item}
            guard let next=last,next.at<=now,cal.isDate(item.at,inSameDayAs:next.at),
                  let a=item.odometer,let b=next.odometer else {continue}
            let dt=next.at.timeIntervalSince(item.at)
            guard (1...600).contains(dt),b>=a,b-a<=180*dt/3600 else {continue}
            let n=Int(cal.startOfDay(for:item.at).timeIntervalSince(first)/86400)
            if sums.indices.contains(n){sums[n]=(sums[n] ?? 0)+b-a}
        }
        return sums
    }
    var body:some View {
        let month=store.monthlyDistance(at:now)
        let bars=series
        let peak=max(1,bars.compactMap{$0}.max() ?? 1)
        Button(action:history){
            VStack(alignment:.leading,spacing:11){
                HStack {
                    Label(month.partial && month.km != nil ? "本月已记录":"本月里程",systemImage:"chart.xyaxis.line")
                        .font(.headline)
                    Spacer()
                    Image(systemName:"chevron.right").foregroundStyle(.secondary)
                }
                HStack(alignment:.firstTextBaseline,spacing:5){
                    Text(month.km.map{$0.formatted(.number.precision(.fractionLength(0...1)))} ?? "—")
                        .font(.system(size:31,weight:.medium,design:.rounded)).monospacedDigit()
                    Text("km")
                }
                if bars.compactMap({$0}).count>=2 {
                    HStack(alignment:.bottom,spacing:5){
                        ForEach(bars.indices,id:\.self){ i in
                            RoundedRectangle(cornerRadius:4)
                                .fill(bars[i] == nil ? Color.secondary.opacity(0.2) : Color.teal.opacity(i==13 ? 1:0.75))
                                .frame(height:bars[i].map{max(3,44*$0/peak)} ?? 1)
                        }
                    }.accessibilityHidden(true)
                    Text("近 14 天观测里程 · 空缺日未计入").font(.caption2).foregroundStyle(.secondary)
                } else {Text("查看能耗与历史行程").font(.footnote).foregroundStyle(.secondary)}
            }.duoCard()
        }.buttonStyle(.plain)
    }
}
