import Foundation

struct DriveInterval: Identifiable {
    let id: String
    let start: CarReading
    let end: CarReading
    let distance: Double
    let drop: Double
    let rejection:String?
    var eligible:Bool {rejection==nil}
    let excluded: Bool
}

struct Journey {
    let points: [CarReading]
    let intervals: [DriveInterval]
    let observedKM: Double
    let suggestedRate: Double?
    let eligibleKM: Double
    let eligibleCount: Int
    let eligibleDrop:Double
    let reviewed:Int
    let dropMAE:Double?
    let chart:[ChartPoint]

    // Early observations should not replace months of history after one commute.
    // One full battery of eligible drops gradually takes the place of the reference.
    func estimate(reference:Double?) -> (rate:Double,measuredWeight:Double)? {
        guard let rate=suggestedRate else {return nil}
        guard let reference,(0.5...15).contains(reference),eligibleDrop<100 else {return (rate,1)}
        let w=eligibleDrop/100
        return (rate*w+reference*(1-w),w)
    }

    struct ChartPoint {
        let index:Int
        let run:Int
        let showDot:Bool
    }
    // Keep the first, last and both extremes in each bucket. Gaps remain gaps,
    // and scrubbing or selecting a row always uses the original readings.
    private static func plot(_ rows:[CarReading]) -> [ChartPoint] {
        let step=rows.count<=1024 ? 1 : (rows.count+255)/256
        var indices=[Int]()
        for start in stride(from:0,to:rows.count,by:step) {
            let end=min(rows.count,start+step)-1
            var low=start,high=start
            for i in start...end {
                if rows[i].soc<rows[low].soc {low=i}
                if rows[i].soc>rows[high].soc {high=i}
            }
            for i in [start,min(low,high),max(low,high),end] where indices.last != i {indices.append(i)}
        }
        var runs=[Int](),run=0,cursor=0
        for i in indices {
            while cursor<i {
                if rows[cursor+1].at.timeIntervalSince(rows[cursor].at)>600 {run+=1}
                cursor+=1
            }
            runs.append(run)
        }
        return indices.indices.map { j in
            let single=(j==0 || runs[j-1] != runs[j]) && (j+1==runs.count || runs[j+1] != runs[j])
            return ChartPoint(index:indices[j],run:runs[j],showDot:single || rows.count<14)
        }
    }

    // Supply readings from one car. Use vehicle report time, not the polling time.
    init(_ readings: [CarReading], excluding: Set<String> = []) {
        let ordered:[CarReading]
        if zip(readings,readings.dropFirst()).allSatisfy({$0.at<$1.at}) {
            ordered=readings
        } else {
            let latest = Dictionary(readings.map { ($0.at, $0) }, uniquingKeysWith: {
                $0.checked > $1.checked ? $0 : $1
            })
            ordered = latest.values.sorted { $0.at < $1.at }
        }
        let maxGap: TimeInterval = 10 * 60
        var segments: [DriveInterval] = []
        var active: (start: CarReading, end: CarReading)?

        func append(_ a: CarReading, _ b: CarReading, reason:String?=nil) {
            guard let first = a.odometer, let last = b.odometer else { return }
            let distance = last - first
            let drop = a.soc - b.soc
            let rejection:String?
            if let reason {rejection=reason}
            else if distance<20 {rejection="不足 20 km"}
            else if drop<10-1e-8 {rejection="电量降幅不足 10 个百分点"}
            else if !(0.5...15).contains(distance/drop) {rejection="里程与电量降幅不符"}
            else {rejection=nil}
            // Keep exclusions stable when a later sample extends an ongoing drive.
            let id = String(a.at.timeIntervalSinceReferenceDate.bitPattern, radix: 16)
            segments.append(DriveInterval(id: id, start: a, end: b, distance: distance,
                                          drop: drop, rejection: rejection, excluded: excluding.contains(id)))
        }
        func finish() {
            if let active { append(active.start, active.end) }
            active = nil
        }

        for (a, b) in zip(ordered, ordered.dropFirst()) {
            let elapsed = b.at.timeIntervalSince(a.at)
            guard let first = a.odometer, let last = b.odometer,
                  (0...9_999_999).contains(first), (first...9_999_999).contains(last),
                  (0...100).contains(a.soc), (0...100).contains(b.soc),
                  elapsed > 0, last - first <= 180 * elapsed / 3600 else {
                finish()
                continue
            }
            if elapsed > maxGap || b.soc > a.soc {
                finish()
                if last > first { append(a,b,reason:elapsed>maxGap ? "上报间隔超过 10 分钟":"途中电量回升") }
            } else if last == first {
                // A brief standstill need not split a journey. Never count trailing idle drain.
                if let active, b.at.timeIntervalSince(active.end.at)>maxGap || active.end.soc-b.soc>=2-1e-8 {finish()}
            } else {
                // Several short idle reports cannot bridge two distant movements.
                if let active, b.at.timeIntervalSince(active.end.at)>maxGap {finish()}
                active = (active?.start ?? a, b)
            }
        }
        finish()

        points = ordered
        chart = Self.plot(ordered)
        intervals = segments.reversed()
        observedKM = segments.reduce(0) { $0 + $1.distance }
        let usable = segments.filter { $0.eligible && !$0.excluded }
        eligibleCount = usable.count
        // Score a segment against earlier ones only. Monthly reports may
        // cover that same period, so evaluate the fully measured phase alone.
        var km=0.0,drop=0.0,error=0.0,tests=0
        for segment in usable {
            if drop>=100 {
                error+=abs(segment.distance*drop/km-segment.drop)
                tests+=1
            }
            km+=segment.distance
            drop+=segment.drop
        }
        reviewed=tests
        dropMAE=tests>=3 ? error/Double(tests):nil
        eligibleKM=km
        eligibleDrop=drop
        suggestedRate = drop > 0 ? eligibleKM / drop : nil
    }
}
