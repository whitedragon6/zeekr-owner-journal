import Foundation

// swiftc Readings.swift OwnerFeed.swift Journey.swift Tests/JourneyTest.swift -o /tmp/owner-journey
@main struct JourneyTest {
    static func main() {
        func point(_ minute:Int,_ soc:Double,_ km:Double) -> CarReading {
            let when=Date(timeIntervalSince1970:1_800_000_000+60*Double(minute))
            return CarReading(at:when,checked:when,soc:soc,range:nil,odometer:km)
        }
        let start=[point(0,90,0),point(8,86,12)]
        let interrupted=Journey(start+[point(17,84,12),point(25,80,24)])
        precondition(interrupted.eligibleCount==0 && interrupted.intervals.count==2 && interrupted.observedKM==24)
        let gap=Journey(start+[point(17,86,12),point(25,80,24)])
        precondition(gap.eligibleCount==0 && gap.intervals.count==2)
        let idle=Journey(start+[point(9,85,12),point(10,84,12),point(16,80,24)])
        precondition(idle.eligibleCount==0 && idle.intervals.count==2)
        let city=Journey(start+[point(9,86,12),point(18,80,24)])
        precondition(city.eligibleCount==1 && city.eligibleDrop==10 && city.suggestedRate==2.4)
        let blend=city.estimate(reference:4)!
        precondition(blend.measuredWeight==0.1 && abs(blend.rate-3.84)<1e-8)
        precondition(city.estimate(reference:nil)?.rate==2.4 && city.estimate(reference:0)?.rate==2.4)
        let excluded=Journey(city.points,excluding:[city.intervals[0].id])
        precondition(excluded.estimate(reference:4)==nil && excluded.eligibleKM==0)
        let large=Journey((0...10).map {point($0*10,100-10*Double($0),25*Double($0))})
        precondition(large.estimate(reference:4)?.rate==2.5 && large.estimate(reference:4)?.measuredWeight==1)
        precondition(Journey([point(0,80,0),point(12,70,22)]).intervals.first?.rejection=="上报间隔超过 10 分钟")
        precondition(Journey([point(0,80,0),point(10,90,22)]).intervals.first?.rejection=="途中电量回升")
        var route=[CarReading]()
        for i in 0..<8 {
            // An explicit recharge separates constant-consumption observations.
            let minutes=i*20, km=Double(i*25)
            route.append(point(minutes,90,km))
            route.append(point(minutes+10,i==7 ? 60:70,km+25))
        }
        let checked=Journey(route)
        precondition(checked.reviewed==3 && abs(checked.dropMAE!-10.0/3)<1e-8)
        let ignored=Journey(route,excluding:[checked.intervals[0].id])
        precondition(ignored.reviewed==2 && ignored.dropMAE==nil)
        let values=(0..<60_000).map { i in point(i+(i>31_111 ? 15:0),i==45_210 ? 100:i==6_001 ? 0:55,Double(i)) }
        let j=Journey(values)
        let indices=j.chart.map(\.index)
        precondition(j.points.count==60_000 && indices.count<=1024 && indices.first==0 && indices.last==59_999)
        precondition(indices.contains(6_001) && indices.contains(45_210) && indices==Array(Set(indices)).sorted())
        precondition(j.chart.allSatisfy{$0.run==($0.index>31_111 ? 1:0)})
        let isolated=Journey((0..<1500).map {point($0*11,50,0)})
        precondition(isolated.chart.allSatisfy(\.showDot))
        precondition(Journey([]).chart.isEmpty && Journey([point(0,0,0)]).chart.count==1)
        print("Continuous, idle, charge, gap, exclusion and month blending passed. 60000 points ->",indices.count,"chart points.")
    }
}
