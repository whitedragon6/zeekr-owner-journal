import Foundation

struct ChargingObservation: Equatable {
    struct Segment: Identifiable, Equatable {
        let start: Date
        let initial: Double
        let direct: Bool
        struct Sample: Equatable { let at: Date; let soc: Double }
        var updates = [Sample]()
        var end: Date { updates.last?.at ?? start }
        var final: Double { updates.last?.soc ?? initial }
        var count: Int { updates.count + 1 }
        var id: Date { start }
        var seconds: TimeInterval { end.timeIntervalSince(start) }
        var gain: Double { final - initial }
        func nominalKWh(_ capacity:Double) -> Double { gain * capacity / 100 }
    }

    let segments: [Segment]
    let sampled: Int
    let active: Int
    let usable: Int
    var seconds: TimeInterval { segments.reduce(0) { $0 + $1.seconds } }
    func nominalKWh(_ capacity:Double) -> Double { segments.reduce(0) { $0 + $1.nominalKWh(capacity) } }

    init(frames: [TelemetryFrame], now: Date = Date()) {
        let since = now.addingTimeInterval(-30 * 86400)
        let groups = Dictionary(grouping: frames.filter { since <= $0.at && $0.at <= now }, by: \.at)
        sampled = groups.count
        var charging = 0, valid = 0
        var current: Segment?
        var previousKM: Double?
        var result: [Segment] = []
        func finish() {
            if let current, current.count >= 2 { result.append(current) }
            current = nil
            previousKM = nil
        }

        for at in groups.keys.sorted() {
            // Polling a cached observation again does not extend a segment.
            guard let group = groups[at], let frame = group.min(by: { $0.checked < $1.checked }),
                  group.allSatisfy({ $0.values == frame.values }),
                  at <= frame.checked, frame.checked <= now, frame.chargingWhenSampled() == true
            else { finish(); continue }
            charging += 1
            guard let soc = frame["chargeLevel"], (0...100).contains(soc),
                  let km = frame["odometer"], (0...9_999_999).contains(km),
                  frame["speed"] == nil || frame["speed"] == 0
            else { finish(); continue }
            valid += 1
            let direct = frame["dcDcConnectStatus"] != 0
            if let run = current {
                let dt = at.timeIntervalSince(run.end)
                let delta = soc - run.final
                // Screen discontinuities, allowing one point for display rounding.
                if run.direct == direct && previousKM == km && dt > 0 && dt <= 600 && delta >= 0 && delta <= 1 + 20 * dt / 60 {
                    current?.updates.append(.init(at: at, soc: soc))
                    continue
                }
                finish()
            }
            current = Segment(start: at, initial: soc, direct: direct)
            previousKM = km
        }
        finish()
        active = charging
        usable = valid
        segments = result.reversed()
    }

    // DriveStore keeps vehicle frames ordered. Only the contiguous tail can be the current session.
    static func current(_ frames: [TelemetryFrame], at stamp: Date) -> Segment? {
        guard let last = frames.last, last.at == stamp, last.chargingWhenSampled() == true else { return nil }
        var first = frames.count - 1
        while first > 0 {
            let earlier = frames[first - 1]
            guard (0...600).contains(frames[first].at.timeIntervalSince(earlier.at)) else { break }
            first -= 1
            if earlier.chargingWhenSampled() != true { break }
        }
        guard first < frames.count - 1 else { return nil }
        let window = ChargingObservation(frames: Array(frames[first...]), now: last.checked)
        guard let result = window.segments.first, result.end == stamp else { return nil }
        return result
    }

    var emptyReason: String? {
        if !segments.isEmpty { return nil }
        if sampled == 0 { return "近 30 天还没有车端上报记录。" }
        if active == 0 { return "近 30 天的记录里，没有能确认正在充电的采样点。" }
        if usable < 2 { return "检测到充电，但同时有有效电量和里程的静止记录不足两条。" }
        return "有充电记录，但没有连续两次观测同时符合时间、里程与电量条件。"
    }
}

enum ChargeClock: Equatable {
    case missing, awaitingReport, historical(Int), counting(minutes: Int, end: Date)

    init(at report: Date, minutes: Int?, now: Date) {
        let age = now.timeIntervalSince(report)
        guard (0...900).contains(age), let minutes, (1...2045).contains(minutes) else {
            self = .missing; return
        }
        let end = report.addingTimeInterval(Double(minutes) * 60)
        if now >= end { self = .awaitingReport }
        else if age > 180 { self = .historical(minutes) }
        else { self = .counting(minutes: Int(ceil(end.timeIntervalSince(now) / 60)), end: end) }
    }
}

#if !TELEMETRY_TESTS
import SwiftUI

struct ChargingHistory: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private let data: ChargingObservation
    private var accent: Color {
        scheme == .dark ? Color(red: 0.52, green: 0.85, blue: 1) : Color(red: 0.02, green: 0.36, blue: 0.73)
    }

    let capacity: Double
    init(frames: [TelemetryFrame],capacity:Double) {
        self.capacity=capacity
        data = ChargingObservation(frames: frames)
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geo in
                if geo.size.width >= 650 && !data.segments.isEmpty {
                    HStack(alignment: .top, spacing: 0) {
                        ScrollView { overview.padding(18) }.frame(width: geo.size.width * 0.45)
                        Divider()
                        ScrollView { records.padding(18) }
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) {
                            overview
                            if !data.segments.isEmpty { records }
                        }.padding(18)
                    }
                }
            }
            .font(.system(.body, design: .rounded)).monospacedDigit()
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("充电片段")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .tint(accent)
        }
    }

    private func n(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        if s < 60 { return s == 0 && seconds > 0 ? "不足 1 秒" : "\(s) 秒" }
        if s < 3600 { return "\(s / 60) 分钟" }
        return "\(s / 3600) 小时 \(s % 3600 / 60) 分"
    }

    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }

    private func stamp(_ date: Date, showDay: Bool) -> String {
        var style = Date.FormatStyle.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
        if showDay { style = style.month(.twoDigits).day(.twoDigits) }
        style.locale = Locale(identifier: "zh_CN")
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("近 30 天观测", systemImage: "bolt.fill").font(.headline).foregroundStyle(accent)
            if let reason = data.emptyReason {
                Text("暂未形成片段").font(.title2.bold())
                Text(reason).font(.subheadline).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(duration(data.seconds)).font(.system(size: 34, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.65)
                    Text("累计观测时长 · \(data.segments.count) 段").font(.subheadline).foregroundStyle(.secondary)
                }
                LabeledContent("折算净增量", value: "约 \(n(data.nominalKWh(capacity))) kWh")
                    .font(.headline)
            }
            Divider()
            Text("仅汇总连续观测到的部分。同一次充电可能分成多段，首尾时间取自车端上报，均为北京时间。")
                .font(.footnote).foregroundStyle(.secondary)
            Text("电量升幅按标称 \(n(capacity)) kWh 折算，实际可用容量和电量取整会影响结果。不能据此推算充电桩计量或费用。")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("哪些记录会计入") {
                Text("连续两次都在充电且交直流类型一致，间隔不超过 10 分钟，总里程相同且电量未下降。遇到记录缺失、状态矛盾或车辆移动就分段。为过滤突跳，上升幅度最多按每分钟 20 个百分点再加 1 个百分点取整余量筛选。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
            }.font(.subheadline.weight(.medium))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var records: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            Text("片段明细").font(.title3.bold()).padding(.bottom, 4)
            ForEach(data.segments) { item in
                let day = stamp(item.start, showDay: true)
                let sameDate = calendar.isDate(item.start, inSameDayAs: item.end)
                VStack(alignment: .leading, spacing: 8) {
                    Text(day + " – " + stamp(item.end, showDay: !sameDate))
                        .font(.subheadline.weight(.medium))
                    HStack {
                        Text("\(n(item.initial))% → \(n(item.final))%").font(.headline)
                        Spacer()
                        Text("+\(n(item.gain)) 个百分点").foregroundStyle(accent).font(.subheadline.weight(.medium))
                    }
                    HStack {
                        Text((item.direct ? "直流 · " : "交流 · ") + duration(item.seconds) + " · \(item.count) 个点")
                        Spacer()
                        Text("净增约 \(n(item.nominalKWh(capacity))) kWh")
                    }.font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 14).accessibilityElement(children: .combine)
                Divider()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
