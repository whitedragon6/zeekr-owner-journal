import Foundation

// Standalone macOS tests. The adapter cannot make requests in this executable.
// swiftc PhoneFeed.swift Readings.swift OwnerFeed.swift Tests/PhoneStateTest.swift -o /tmp/owner-phone-tests
final class PhoneExchange: @unchecked Sendable {
    func cancel() {}
    func performOwnerRequest(_ data:Data,expires:Date) -> Data? {fatalError("unexpected control request")}
    func performRequest(_ data:Data) -> Data? {fatalError("unexpected network call")}
}

@main struct PhoneStateTest {
    static func main() throws {
        let now=Date(timeIntervalSince1970:1_800_000_000)
        let time:Int64=1_800_000_000_000
        let mock="1"+String(repeating:"0",count:10)
        for s in [mock,"+86 "+mock,"0086"+mock,"＋８６ １００－００００－００００"] {
            precondition(mainlandMobile(s)==mock)
        }
        for s in ["+1"+mock,"86"+mock,"0"+mock,"x"+mock,"+86 0","+"+mock+"!",mock+mock] {
            precondition(mainlandMobile(s)==nil)
        }
        for (charge,text) in [(64.5,"64.5%"),(76.0,"76%"),(0.0,"0%"),(100.0,"100%")] {
            let reading=CarReading(at:now,checked:now,soc:charge,range:nil,odometer:nil)
            precondition(reading.soc==charge && reading.batteryText.replacingOccurrences(of:",",with:".")==text)
        }
        var state=PhoneState(vin:"synthetic",session:[:])
        let first=PhoneSample(at:time-8000,checked:time-5000,battery_pct:71,range_km:340,
                              odometer_km:9000,tyres_kpa:[210,218,220,228],cabin_c:20)
        try state.accept(first,now:now)
        func sparse(_ at:Int64, _ battery:Double=71, range:Double?=nil) -> PhoneSample {
            PhoneSample(at:at,checked:time,battery_pct:battery,range_km:range,odometer_km:nil,
                        tyres_kpa:nil,cabin_c:nil)
        }
        var relink = sparse(first.at)
        try relink.reconcileDisplay(with:first.point)
        precondition(relink.range_km==340 && relink.odometer_km==9000)
        precondition(relink.tyres_kpa==nil && relink.cabin_c==nil && relink.signals==nil && relink.remoteClimate==nil)
        for offset:Int64 in [-1,1] {
            var other=sparse(first.at+offset)
            try other.reconcileDisplay(with:first.point)
            precondition(other.range_km==nil && other.odometer_km==nil)
        }
        for var invalid in [sparse(first.at,70),sparse(first.at,range:341)] {
            do {try invalid.reconcileDisplay(with:first.point);fatalError("same-report mismatch accepted")}
            catch PhoneIssue.history {}
        }
        try state.accept(sparse(first.at),now:now)
        let merged=state.queue[0]
        precondition(state.queue.count==1 && merged.checked==time && merged.range_km==340 &&
                     merged.odometer_km==9000 && merged.tyres_kpa==first.tyres_kpa && merged.cabin_c==20)
        for conflict in [sparse(first.at,70),sparse(first.at,range:341),sparse(first.at-1)] {
            do {try state.accept(conflict,now:now);fatalError("conflict accepted")}
            catch PhoneIssue.temporary {} catch PhoneIssue.delayed {}
        }
        precondition(state.queue.count==1 && state.queue.last?.battery_pct==71)
        try state.accept(sparse(first.at+1),now:now)
        precondition(state.queue.count==2 && state.queue.last?.range_km==nil && state.queue.last?.tyres_kpa==nil)
        precondition(!state.ready(at:now.addingTimeInterval(7),manual:true))
        precondition(state.ready(at:now.addingTimeInterval(8),manual:true))
        precondition(!state.ready(at:now.addingTimeInterval(24),manual:false))
        precondition(PhoneState.controlDelay(last:now,now:now.addingTimeInterval(2))==6)
        precondition(PhoneState.controlDelay(last:now,now:now.addingTimeInterval(10))==0)
        precondition(PhoneState.controlDelay(last:now,now:now.addingTimeInterval(-100))==8)
        state.fail(.network,now:now)
        precondition(!state.ready(at:now,manual:true) && state.ready(at:now,manual:false,networkReturned:true))
        state.fail(.limited,now:now)
        precondition(!state.ready(at:now.addingTimeInterval(899),manual:true,networkReturned:true))
        precondition(state.ready(at:now.addingTimeInterval(900),manual:true))
        state.fail(.temporary,now:now,serverDelay:1800)
        precondition(!state.ready(at:now.addingTimeInterval(1799),manual:true,networkReturned:true))
        precondition(state.ready(at:now.addingTimeInterval(1800),manual:false))
        state.fail(.limited,now:now,serverDelay:999999)
        precondition(state.retryAfter==now.addingTimeInterval(86400))
        state.fail(.auth,now:now)
        precondition(!state.ready(at:now.addingTimeInterval(3600),manual:true,networkReturned:true))
        for i:Int64 in 2...65 {try state.accept(sparse(first.at+i),now:now)}
        var pacing=PhoneState(vin:"synthetic",session:[:])
        let touched=PhoneSample(at:time-120_000,checked:time,battery_pct:71,range_km:340,
                                odometer_km:9000,tyres_kpa:nil,cabin_c:nil)
        try pacing.accept(touched,now:now)
        precondition(pacing.foregroundInterval(now:now)==30)
        var parked=first
        parked.signals=["speed":0,"gearAutoStatus":0,"dcDcConnectStatus":0,"statusOfChargerConnection":0,"chargerState":0]
        pacing.queue.append(parked)
        precondition(pacing.foregroundInterval(now:now)==60)
        precondition(pacing.foregroundInterval(now:now.addingTimeInterval(2000))==90)
        for key in ["chargerState","gearAutoStatus","speed"] {
            pacing.queue[1].signals=[key:3]
            if key=="chargerState" {pacing.queue[1].signals=[key:2]}
            precondition(pacing.foregroundInterval(now:now)==25)
        }
        let saved=try PropertyListEncoder().encode(state)
        let restored=try PropertyListDecoder().decode(PhoneState.self,from:saved)
        precondition(restored.binding==state.binding && restored.queue.count==48 &&
                     restored.queue.first?.at==first.at+18 && restored.lastFailure==nil && !restored.needsLogin)
        precondition(restored.missed(since:first.point.at)==Date(timeIntervalSince1970:Double(first.at+17)/1000))
        precondition(restored.missed(since:nil)==nil && restored.missed(since:now)==nil)
        do {
            var earlier=first
            earlier.signals=["speed":32,"gearAutoStatus":3]
            var more=sparse(first.at)
            more.signals=["winPosDriver":10]
            var same=PhoneState(vin:"synthetic",session:[:])
            try same.accept(earlier,now:now)
            same.record(.login,previous:nil)
            try same.accept(more,now:now)
            same.record(.manual,previous:first.at)
            precondition(same.queue.last?.signals==["speed":32,"gearAutoStatus":3,"winPosDriver":10])
            precondition(same.recent?.first?.changed==false && same.recent?.last?.changed==true)
            more.signals=["speed":0]
            try same.accept(more,now:now)
            more.signals=["speed":32]
            try same.accept(more,now:now)
            precondition(same.queue.last?.signals==[:])
            let temperature=PhoneSample(at:first.at,checked:time,battery_pct:71,range_km:nil,
                                        odometer_km:nil,tyres_kpa:[222,224,226,228],cabin_c:25)
            try same.accept(temperature,now:now)
            try same.accept(temperature,now:now)
            precondition(same.queue.last?.tyres_kpa==nil && same.queue.last?.cabin_c==nil)
            for _ in 0..<13 {same.record(.background,previous:first.at,issue:.network)}
            precondition(same.recent?.count==12 && same.recent?.first?.issue == .network)
            // Simulate a beta-2 keychain record with no optional diagnostics.
            var old=try PropertyListSerialization.propertyList(from:saved,format:nil) as! [String:Any]
            for key in ["recent","droppedThrough","mileageFloor","serverResume","safetyFields"] {old.removeValue(forKey:key)}
            let legacy=try PropertyListSerialization.data(fromPropertyList:old,format:.binary,options:0)
            let decoded=try PropertyListDecoder().decode(PhoneState.self,from:legacy)
            precondition(decoded.queue.count==48 && decoded.recent==nil && decoded.binding==state.binding)
        }
        // No coordinates or control details may survive in historical frames.
        var capture=PhoneState(vin:"synthetic",session:[:])
        var previousPoint=touched
        previousPoint.signals=["speed":0,"gearAutoStatus":0,"centralLockingStatus":2]
        previousPoint.remoteClimate=true
        try capture.accept(previousPoint,now:now)
        var next=PhoneSample(at:time-1000,checked:time,battery_pct:70,range_km:335,
                             odometer_km:9001,tyres_kpa:nil,cabin_c:nil)
        next.signals=["speed":15,"gearAutoStatus":3]
        try capture.accept(next,now:now)
        let history=try SyncedVehicle(batch:capture.batch(since:nil),previous:nil,now:now)
        precondition(history.frames?.count==2 && history.frames?.first?["speed"]==0)
        precondition(capture.queue.first?.signals==nil && capture.queue.first?.remoteClimate==nil)
        precondition(history.frames?.first?["centralLockingStatus"]==nil)
        let encoded=try JSONEncoder().encode(history)
        let keys=String(decoding:encoded,as:UTF8.self)
        for key in ["latitude","longitude","marker","session","centralLockingStatus","ticket","synthetic"] {
            precondition(!keys.contains(key))
        }
        let restoredHistory=try JSONDecoder().decode(SyncedVehicle.self,from:encoded)
        let replayed=try SyncedVehicle(batch:capture.batch(since:previousPoint.point.at),previous:restoredHistory,now:now)
        precondition(replayed.frames==history.frames && replayed.readings==history.readings)
        let backwards=PhoneSample(at:time,checked:time,battery_pct:70,range_km:nil,odometer_km:8999,
                                  tyres_kpa:nil,cabin_c:nil)
        do {try state.accept(backwards,now:now);fatalError("mileage regressed after sparse window")}
        catch PhoneIssue.delayed {}
        state.fail(.network,now:now,serverDelay:1200)
        precondition(!state.ready(at:now,manual:true,networkReturned:true))
        precondition(state.ready(at:now.addingTimeInterval(1200),manual:true,networkReturned:true))
        print("Phone state: duplicate and partial fields, stale and conflicting points, rate limits, queue and restore passed.")
    }
}
