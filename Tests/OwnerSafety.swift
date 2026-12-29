import Foundation

final class PhoneExchange: @unchecked Sendable {
    func cancel() {}
    func performRequest(_ data:Data) -> Data? {fatalError("network unavailable")}
    func performOwnerRequest(_ data:Data,expires:Date) -> Data? {fatalError("no vehicle")}
}

final class DriveStore {
    var revision=1, automaticChecks=true
    var sentryCode:Double?
    var synced:SyncedVehicle?
    var isDemo=false,connected=true
    var syncError:String?,detailNote:String?,matchedFrame:TelemetryFrame?
    var remoteClimate:(at:Date,on:Bool)?
}
final class ControlRelay {
    var legacyCalls=0
    var allowOwner=true
    func prepareOwner(_ action:OwnerAction)->Bool {allowOwner}
    func marked(_ x:CarAction)->Bool {legacyCalls+=1;return true}
    func cancel() {}
    func prepare(_ x:CarAction,store:DriveStore)->Bool {legacyCalls+=1;return true}
}
@main struct Checks {
    @MainActor static func main() throws {
        let store=DriveStore(),relay=ControlRelay()
        let initial=HomeActions.initial
        let native=initial+[.sentryOn,.sentryOff]
        precondition(Set(native.map{ $0.id })==Set(OwnerAction.allCases.map{ $0.id }))
        precondition(Set(native+[.status])==Set(CarAction.all.filter{ !$0.needsHomeShortcut }))
        relay.allowOwner=false
        for action in native {
            var denied=ControlRequest()
            denied.begin(action,relay:relay,store:store)
            precondition(denied.native==nil && denied.setup==nil && denied.selected==nil && !denied.vehicle)
        }
        precondition(relay.legacyCalls==0)
        relay.allowOwner=true
        print("PASS 7 denied in-app reviews never fall back to shortcuts; 15 optional extensions correctly marked")
        let base=HomeCluster.layout(initial)
        precondition(base.count==3 && base[0].second == .airOff && base[1].second == .unlock && base[2].first == .horn)
        precondition(HomeActions(ids:["airOn","airOn","lock","unlock","horn"]).actions == initial)
        precondition(HomeCluster.layout([.unlock,.lock,.horn,.airOff,.airOn]).map{$0.second} == [.lock,nil,.airOn])
        for i in initial.indices {
            for action in CarAction.all {
                var saved=HomeActions(ids:[])
                saved.replace(i,with:action)
                let groups=HomeCluster.layout(saved.actions)
                let flat=groups.flatMap { [$0.first,$0.second].compactMap{$0} }
                precondition(flat==saved.actions && Set(flat).count==5 && flat[i]==action)
                precondition(HomeActions(ids:flat.map{$0.id}).actions==flat)
                precondition(groups.allSatisfy { group in
                    guard let second=group.second else {return true}
                    return Set([group.first,second])==Set([.lock,.unlock]) ||
                           Set([group.first,second])==Set([.airOn,.airOff])
                })
            }
        }
        print("PASS home layout: five actions, 115 slot replacements, invalid restore and reversed neighbours")
        for item in CarAction.all {
            var req=ControlRequest()
            req.begin(item,relay:relay,store:store)
            if let native=OwnerAction(rawValue:item.id) {
                precondition(req.native==native && req.setup==nil && req.selected==nil)
                var legacy=ControlRequest()
                legacy.begin(item,relay:relay,store:store,official:true)
                precondition(legacy.native==nil && legacy.selected==item)
            } else if item == .status {precondition(req.vehicle)}
            else {precondition(req.native==nil && req.selected==item)}
        }
        precondition(OwnerAction.allCases.count==7)
        let now=Date(timeIntervalSince1970:1_800_000_000), vin="TESTVEH1CLE000001"
        let t:Int64=1_800_000_000_000
        var f=["gearAutoStatus":0.0,"speed":0,"centralLockingStatus":2,"trunkOpenStatus":0]
        for side in ["Driver","DriverRear","Passenger","PassengerRear"] {
            f["doorOpenStatus"+side]=0;f["doorLockStatus"+side]=1
        }
        func data(_ age:Int64=60_000,_ checked:Int64=0)->PhoneState {
            var state=PhoneState(vin:vin,session:[:])
            state.queue=[PhoneSample(at:t-age,checked:t-checked,battery_pct:47,range_km:201,
                                     odometer_km:917,tyres_kpa:nil,cabin_c:nil,signals:f)]
            state.safetyFields=f
            return state
        }
        func reading(_ raw:Double?,age:TimeInterval=1,conflict:Bool=false,parked:Bool=true,
                     linked:Bool=true,pending:Date?=nil)->SentryReading {
            SentryReading(raw:raw,reported:now.addingTimeInterval(-age),checked:now,now:now,
                          linked:linked,conflict:conflict,parked:parked,pending:pending)
        }
        precondition(reading(0).current==false && reading(1).current==true && reading(2).current==true)
        for unknown:Double? in [nil,3,4,255,-1,.nan,1.5,.infinity] {
            precondition(reading(unknown).current==nil && reading(unknown).phase == .missing)
        }
        precondition(reading(1,age:900).current==nil && reading(1,age:900).value==true)
        precondition(reading(0,age:-1).current==nil && reading(1,parked:false).current==nil)
        precondition(reading(1,conflict:true).value==nil && reading(1,linked:false).value==nil)
        precondition(reading(0,pending:now).phase == .waiting)
        precondition(reading(1,pending:now.addingTimeInterval(-2)).current==true)
        print("PASS sentry readings, unsupported modes, age, waiting, conflicts and driving")
        var cases=0
        for action in OwnerAction.allCases {
            f["vstdModeStatus"]=action == .sentryOff ? 1:0
            let car=data()
            let review=try OwnerReview(action,state:car,revision:1,now:now)
            precondition(review.suffix=="000001" && review.action==action)
            let adjusted=review.choosing(OwnerClimate(halfDegrees:49,minutes:10)!)
            precondition(adjusted.id==review.id && adjusted.expires==review.expires && adjusted.binding==review.binding)
            if action == .airOn {
                precondition(adjusted.climate?.caption=="24.5°C · 10 分钟" && review.climate == .original)
            } else {precondition(adjusted.climate==nil)}
            try adjusted.check(car,now:now.addingTimeInterval(2))
            precondition((try? adjusted.check(car,now:adjusted.expires))==nil)
            try review.check(car,now:now.addingTimeInterval(10))
            func reject(_ change:(inout PhoneState)->Void) {
                var bad=car
                change(&bad)
                precondition((try? review.check(bad,now:now))==nil)
                cases+=1
            }
            reject{$0.binding=UUID()}
            reject{$0.needsLogin=true}
            reject{$0.lastFailure = .network}
            reject{$0.queue.removeAll()}
            reject{$0.queue[0].signals?.removeValue(forKey:"speed")}
            reject{$0.queue[0].signals?.removeValue(forKey:"gearAutoStatus")}
            reject{$0.queue[0].signals?["speed"]=1}
            for gear in [1.0,2.0,3.0,9.0] {reject{$0.queue[0].signals?["gearAutoStatus"]=gear}}
            reject{$0.queue[0].signals=[:]}
            reject{$0.safetyFields=nil}
            reject{$0.safetyFields?.removeValue(forKey:"gearAutoStatus")}
            reject{$0.safetyFields?.removeValue(forKey:"speed")}
            reject{$0.queue[0].climateConflict=true}
            reject{$0.queue[0].tyreConflict=true}
            reject{$0.queue=data(45_000).queue}
            precondition((try? review.check(car,now:now.addingTimeInterval(45)))==nil)
            for old in [data(901_000),data(65_000,46_000),data(1,-100),data(2,3)] {
                precondition((try? OwnerReview(action,state:old,revision:1,now:now))==nil)
                cases+=1
            }
            if let goal=action.sentryTarget {
                reject{$0.safetyFields=nil}
                reject{$0.safetyFields?.removeValue(forKey:"speed")}
                reject{$0.safetyFields?.removeValue(forKey:"gearAutoStatus")}
                reject{$0.safetyFields?.removeValue(forKey:"vstdModeStatus")}
                for raw:Double? in [nil,goal ? 1:0,3,4,-1,1.5,255] {
                    reject{$0.safetyFields?["vstdModeStatus"]=raw;$0.queue[0].signals?["vstdModeStatus"]=raw}
                }
            }
            if action == .unlock || action == .lock {
                reject{$0.queue[0].signals?["trunkOpenStatus"]=1}
                reject{$0.queue[0].signals?["doorOpenStatusDriver"]=1}
                reject{$0.queue[0].signals?.removeValue(forKey:"doorOpenStatusPassengerRear")}
            }
            if action == .unlock {
                reject{$0.safetyFields?["centralLockingStatus"]=1;$0.queue[0].signals?["centralLockingStatus"]=1}
                reject{$0.queue[0].signals?["centralLockingStatus"]=0}
                reject{$0.queue[0].signals?["doorLockStatusDriver"]=0}
            }
        }
        var split=PhoneState(vin:vin,session:[:])
        var left=data().queue[0]
        left.signals=["gearAutoStatus":0]
        try split.accept(left,now:now)
        left.signals=["speed":0]
        try split.accept(left,now:now)
        precondition(split.queue.last?.signals?.count==2)
        precondition((try? OwnerReview(.airOn,state:split,revision:1,now:now))==nil)
        store.isDemo=true
        for item in native {
            var request=ControlRequest()
            request.begin(item,relay:relay,store:store)
            precondition(request.demoNotice && request.native==nil && request.selected==nil)
        }
        store.isDemo=false
        f["centralLockingStatus"]=1
        let lockReview=try OwnerReview(.lock,state:data(),revision:1,now:now)
        let lockResult=OwnerFlight(review:lockReview,outcome:.done,started:now)
        store.matchedFrame=data(-1000,-1000).queue[0].frame
        precondition(lockResult.observation(store,now:now.addingTimeInterval(2)).matches==nil)
        f["electricParkBrakeStatus"]=1; f["trunkLockStatus"]=1
        store.matchedFrame=data(-1000,-1000).queue[0].frame
        precondition(lockResult.observation(store,now:now.addingTimeInterval(2)).matches==nil)
        f["centralLockingStatus"]=2
        // A brand new observation from a different trip used to rewrite a completed receipt.
        for action in OwnerAction.allCases {
            f["vstdModeStatus"]=action == .sentryOff ? 1:0
            let review=try OwnerReview(action,state:data(),revision:1,now:now)
            var flight=OwnerFlight(review:review,outcome:.done,started:now)
            precondition(flight.receiptDeadline==now.addingTimeInterval(60))
            for offset:Int64 in [-1,0,1,180,181,3600] {
                let t=data(-1000*offset,-1000*offset).queue[0].frame
                store.matchedFrame=t
                store.remoteClimate=(t.at,false)
                store.sentryCode=1
                let stamp=max(now,t.at)
                let valid=action != .horn && offset>0 && offset<=180
                store.synced=try SyncedVehicle(batch:data(-1000*offset,-1000*offset).batch(since:nil),previous:nil,now:stamp)
                let observation=flight.observation(store,now:stamp)
                precondition((observation.matches != nil)==valid)
                if valid {precondition(observation.matches==(action == .lock || action == .airOff || action == .sentryOn))}
                else {precondition(!flight.detail(store,now:stamp).contains("与请求不符"))}
                precondition(flight.observation(store,now:stamp.addingTimeInterval(181)).matches==nil)
            }
            store.matchedFrame=data(-1000,-1000).queue[0].frame
            store.remoteClimate=(now.addingTimeInterval(1),false)
            let at=now.addingTimeInterval(2)
            f["speed"]=42; f["gearAutoStatus"]=3
            store.matchedFrame=data(-1000,-1000).queue[0].frame
            precondition(flight.observation(store,now:at).matches==nil)
            f["speed"]=0; f["gearAutoStatus"]=0
            store.matchedFrame=data(-1000,-1000).queue[0].frame
            store.revision=2
            precondition(flight.observation(store,now:at).matches==nil)
            store.revision=1
            for issue:OwnerOutcome in [.pending,.rejected,.unknown,.limited,.denied,.cancelled,.sending] {
                flight.outcome=issue
                precondition(flight.observation(store,now:at).matches==nil)
            }
        }
        print("PASS: no confirmation from a previous report, wrong session, unrelated later trip or failed command")
        var state=data(), item=data().queue[0]
        item.remoteClimate=true
        try state.accept(item,now:now)
        item.remoteClimate=false
        try state.accept(item,now:now)
        try state.accept(item,now:now)
        precondition(state.queue.last?.remoteClimate==nil && state.queue.last?.signals==[:])
        let wrong=PhoneState(vin:"TESTVEH1CLE000002",binding:state.binding,session:[:],queue:[item],safetyFields:f)
        let original=try OwnerReview(.airOn,state:data(),revision:1,now:now)
        var swapped=wrong
        swapped.binding=original.binding
        precondition((try? original.check(swapped,now:now))==nil)
        print("PASS 23 action routes, 7 native previews, demo mode, explicit shortcut route,",cases,"blocked samples, partial replies, wrong vehicle and climate conflicts")
    }
}
