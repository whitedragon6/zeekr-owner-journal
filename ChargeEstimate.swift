import Foundation

// In-memory planning only. A receipt price and a charge segment never identify a map location.
struct ChargeHistory: Sendable {
    struct Price {
        let perKWh: Double
        let count: Int
    }
    struct Duration {
        let minutes: Int
        let count: Int
    }
    let price: Price?
    private let segments: [ChargingObservation.Segment]

    init(frames: [TelemetryFrame], bills: [LedgerItem], now: Date) {
        segments = ChargingObservation(frames: frames, now: now).segments
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let firstDay = calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now))!
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.calendar = calendar
        date.timeZone = calendar.timeZone
        date.dateFormat = "yyyy-MM-dd"
        var kWh = 0.0, paid = 0.0, count = 0
        for group in Dictionary(grouping: bills, by: \.id).values {
            guard group.count == 1, let bill = group.first, !bill.id.isEmpty,
                  bill.kind == "公充", !bill.estimated, let power = bill.energy,
                  (0.001...1000).contains(power), (0...100).contains(bill.amount / power),
                  let day = date.date(from: bill.date), date.string(from: day) == bill.date,
                  firstDay <= day, day <= now else { continue }
            paid += bill.amount
            kWh += power
            count += 1
        }
        price = kWh > 0 ? Price(perKWh: paid / kWh, count: count) : nil
    }

    func duration(direct: Bool, from: Double, to: Double) -> Duration? {
        guard (0...100).contains(from), (0...100).contains(to), to - from >= 1 else { return nil }
        let times = segments.compactMap { segment -> Double? in
            guard segment.direct == direct, segment.count >= 3, segment.gain >= 3, segment.seconds >= 120,
                  segment.initial <= from, segment.final >= to,
                  let start = segment.crossing(from), let end = segment.crossing(to), end > start else { return nil }
            return end.timeIntervalSince(start) / 60
        }.sorted()
        guard times.count >= 2 else { return nil }
        let median = (times[(times.count - 1) / 2] + times[times.count / 2]) / 2
        return Duration(minutes: max(1, Int(ceil(median))), count: times.count)
    }
}

private extension ChargingObservation.Segment {
    // Interpolate inside a continuous observation only. Never extend a fast low-SOC interval up to 100%.
    func crossing(_ value: Double) -> Date? {
        if value == initial { return start }
        var at = start, soc = initial
        for sample in updates {
            if sample.soc >= value, sample.soc > soc {
                let fraction = (value - soc) / (sample.soc - soc)
                return at.addingTimeInterval(sample.at.timeIntervalSince(at) * fraction)
            }
            at = sample.at
            soc = sample.soc
        }
        return nil
    }
}

struct ChargeEstimate {
    let arrival: Double
    let netKWh: Double
    let usableKM: Double
    let addedKM: Double
    let cost: Double?
    let duration: ChargeHistory.Duration?
    let direct: Bool?
    let driveMinutes: Int
    var totalMinutes: Int? {
        if netKWh == 0 { return driveMinutes }
        return duration.map { driveMinutes + $0.minutes }
    }

    init?(energy: StationEnergy, target: Double, route: StationRoute, type: String?, history: ChargeHistory) {
        guard (0...100).contains(target), let level = energy.arrival(route.distance), level >= 0 else { return nil }
        arrival = level
        driveMinutes = route.minutes
        let needed = max(0, target - level) * energy.capacity / 100
        netKWh = needed
        usableKM = max(0, max(target, level) - energy.reserve) * energy.kmPerPercent
        guard usableKM.isFinite else { return nil }
        addedKM = usableKM - max(0, level - energy.reserve) * energy.kmPerPercent
        cost = history.price.map { $0.perKWh * needed }
        switch type {
        case "直流", "极充", "超充", "快充": direct = true
        case "交流", "慢充": direct = false
        default: direct = nil
        }
        if let direct {
            duration = history.duration(direct: direct, from: level, to: target)
        } else { duration = nil }
    }
}

extension StationPlan {
    struct ChargeOption {
        let index: Int
        let station: NearbyStation
        let drive: Int
        let estimate: ChargeEstimate?

        func caption(reserve: Double?) -> String {
            var notes = ["驾车 \(drive) 分钟"]
            if let reserve {
                guard let estimate else { return "预计无法抵达" }
                notes.append("到站 " + StationMath.percent(estimate.arrival, reserve: reserve))
                if estimate.arrival < reserve { notes.append("低于预留") }
                if let duration = estimate.duration { notes.append("充电约 \(duration.minutes) 分钟") }
                if estimate.netKWh == 0 { notes.append("已达目标") }
            }
            return notes.joined(separator: " · ")
        }
    }

    func chargingOptions(energy: StationEnergy?, target: Double, history: ChargeHistory) -> [ChargeOption] {
        let options = order(driving: true).compactMap { index -> ChargeOption? in
            let station = stations[index]
            guard let route = routes[station.id] else { return nil }
            let estimate = energy.flatMap {
                ChargeEstimate(energy: $0, target: target, route: route, type: station.chargingLabel, history: history)
            }
            return ChargeOption(index: index, station: station, drive: route.minutes, estimate: estimate)
        }
        guard options.allSatisfy({ $0.estimate?.totalMinutes != nil }) else { return options }
        return options.sorted { ($0.estimate?.totalMinutes ?? 0) < ($1.estimate?.totalMinutes ?? 0) }
    }
}

extension StationPlan {
    // Compare only two eligible, timed stops with a positive energy requirement.
    func waitDifference(_ rows: [ChargeOption], reserve: Double) -> (first: Int, second: Int, minutes: Int)? {
        guard rows.allSatisfy({ $0.estimate?.totalMinutes != nil }) else { return nil }
        let eligible = rows.filter { row in
            guard let estimate = row.estimate else { return false }
            return estimate.arrival >= reserve && estimate.netKWh > 0
        }
        guard let selected, eligible.contains(where: { $0.station == selected }),
              let first = eligible.first, let second = eligible.dropFirst().first(where: {
                  first.station == selected || $0.station == selected
              }), let fast = first.estimate?.totalMinutes, let slow = second.estimate?.totalMinutes, fast < slow else { return nil }
        return (first.index + 1, second.index + 1, slow - fast)
    }
}
