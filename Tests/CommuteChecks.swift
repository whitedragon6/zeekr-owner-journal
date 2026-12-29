import Foundation

@main enum CommuteChecks {
    static func main() throws {
        let now=Date(timeIntervalSince1970:1_800_000_000)
        func lead(_ outside:Double?,_ cabin:Double?=nil,_ offset:TimeInterval=0,_ on:Bool=false)->Int? {
            WarmupAdvice(now:now,departure:now.addingTimeInterval(offset),outside:outside,freshCabin:cabin,remote:on,target:24).lead
        }
        precondition(lead(nil)==nil && lead(0)==8 && lead(4.9)==5 && lead(5)==3 && lead(10)==0)
        precondition(lead(-3,23)==0 && lead(-3,23,3600)==8 && lead(4,nil,0,true)==0)
        precondition(lead(8,2)==5 && lead(nil,4)==5 && lead(nil,.nan)==nil)
        let air=OwnerClimate(halfDegrees:49,minutes:10)!
        precondition(air.degrees=="24.5°C" && OwnerClimate(rawValue:air.rawValue)==air)
        for t in ["30/5","57/5","48/7","48/5/5","5//15","not valid"] {precondition(OwnerClimate(rawValue:t)==nil)}
        precondition(OwnerClimate.original.rawValue=="44/15")
        print("PASS heat timing, current cabin, forecast, stale inputs and user selections")

        var temps=[String:Double]()
        var days=[ReportDay]()
        for i in 1...24 {
            temps[String(format:"2025-12-%02d",i)] = i>16 ? 18:4
            let k:Double=i>8 && i<=16 ? 30:10
            days.append(ReportDay(day:i,km:k,minutes:k*3,moving:k*(i>8 ? 0.2:0.28),stationary:8))
        }
        let detail=MonthDetail(trips:50,hours:20,farthest:30,longest:1,moving:86.4,charges:4,daily:days)
        let month=EnergyMonth(month:"2025-12",distance:400,energy:278.4,dynamic:21.6,partial:false,detail:detail)
        let profile=CommuteProfile(months:[month],weather:temps)
        let cold=profile.reference(temperature:0)
        precondition(cold.bucket.count==8 && abs(cold.rate!-28)<1e-6)
        precondition(abs(cold.middle!.lowerBound-28)<0.001 && abs(cold.middle!.upperBound-28)<0.001)
        precondition(profile.reference(temperature:3,continued:true).rate==20)
        precondition(profile.reference(temperature:20).rate==20)
        precondition(profile.reference(temperature:nil).band==nil)
        precondition(profile.reference(temperature:40).band==nil)
        precondition(CommuteProfile(months:[]).reference(temperature:2).rate==nil)
        let result=cold.estimate(km:5,soc:75,reserve:15,capacity:95)!
        precondition(abs(result.energy-1.4)<1e-6 && result.remaining==203 && abs(result.arrival!-73.5263)<0.001)
        precondition(cold.estimate(km:5,soc:12,reserve:15,capacity:95)?.remaining==0)
        precondition(cold.estimate(km:5,soc:nil,reserve:15,capacity:95)?.remaining==nil)
        for invalid in [0.0,-1,.infinity,.nan,21] {precondition(cold.estimate(km:invalid,soc:50,reserve:15,capacity:95)==nil)}
        print("PASS separate short and continuous rates, missing weather, reserve and valid distances")

        func batch(_ loss:Double,_ n:Int=5,_ bad:String="",singleDay:Bool=false)->ShortTripCheck {
            var points=[CarReading](), frames=[TelemetryFrame]()
            for i in 0..<n {
                let t=now.addingTimeInterval(Double(i+1-n)*(singleDay ? 3600:86400)-2000)
                for j in 0...4 {
                    let date=t.addingTimeInterval(Double(j)*300)
                    let km=Double(i)*5+Double(j)*1.25
                    let soc=90-Double(i)*loss-Double(j)*loss/4
                    var f=["speed":j==0 || j==4 ? 0.0:15,"gearAutoStatus":j==0 || j==4 ? 0:3,
                           "statusOfChargerConnection":0,"dcDcConnectStatus":0,"chargerState":0,
                           "disChargeConnectStatus":0,"chargeLevel":soc,"odometer":km,"distanceToEmptyOnBatteryOnly":300]
                    if bad=="plug" && j==1 {f["dcDcConnectStatus"]=1}
                    if bad=="mismatch" && j==1 {f["odometer"]=44}
                    if ["moving","parkAfter","parkLate","chargeAfter"].contains(bad) && j==4 {f["speed"]=15;f["gearAutoStatus"]=3}
                    if bad=="unknown" && j==3 {f["speed"]=nil}
                    if bad=="gap" && (1...3).contains(j) {continue}
                    points.append(CarReading(at:date,checked:date,soc:soc,range:300,odometer:km))
                    if bad=="absent" && j==2 {continue}
                    frames.append(TelemetryFrame(at:date,checked:date,values:TelemetryFrame.keys.map{f[$0]}))
                    if bad=="duplicate" && j==1 {
                        f["gearAutoStatus"]=0
                        frames.append(TelemetryFrame(at:date,checked:date,values:TelemetryFrame.keys.map{f[$0]}))
                    }
                    if j==4, ["parkAfter","parkLate","chargeAfter"].contains(bad) {
                        let park=date.addingTimeInterval(bad=="parkLate" ? 700:30)
                        f["gearAutoStatus"]=0;f["speed"]=0
                        if bad=="chargeAfter"{f["dcDcConnectStatus"]=1}
                        points.append(CarReading(at:park,checked:park,soc:soc,range:300,odometer:km))
                        frames.append(TelemetryFrame(at:park,checked:park,values:TelemetryFrame.keys.map{f[$0]}))
                    }
                }
            }
            let journey=Journey(points)
            let ignored:Set<String>=bad=="ignore" ? Set(journey.intervals.map(\.id)):[]
            return ShortTripCheck(journey:Journey(points,excluding:ignored),frames:frames,gap:nil,now:now,capacity:95)
        }
        func test(_ check:ShortTripCheck)->ShortTripCheck.Result {check.evaluate(profile:profile,daily:[:],now:now)}
        precondition(test(batch(3)).high)
        precondition(test(batch(3,5,"parkAfter")).high,"movement before final parked sample")
        precondition(test(batch(3,5,"parkLate")).count==0)
        precondition(test(batch(3,5,"chargeAfter")).count==0)
        precondition(test(batch(3,5,"duplicate")).count==0)
        precondition(test(batch(3,5,"gap")).count==0)
        precondition(!test(batch(3,1)).complete && !test(batch(3,singleDay:true)).high)
        precondition(!test(batch(2)).high && !test(batch(1)).high)
        for key in ["plug","mismatch","moving","unknown","gap","absent","ignore"] {
            precondition(test(batch(3,5,key)).count==0,key)
        }
        precondition(!batch(3).evaluate(profile:profile,daily:[:],now:now.addingTimeInterval(16*86400)).complete)
        print("PASS short-trip signal aggregation, P gear, missing/charging/conflicting frames, single-day and SOC noise")
        precondition(cold.estimate(km:4,soc:50,reserve:10,capacity:.nan)==nil)
        precondition(abs(cold.estimate(km:4,soc:50,reserve:10,capacity:80)!.drop-1.4)<1e-7)
        let observations=(0..<12).map{i in
            ShortTripCheck.Sample(end:now.addingTimeInterval(Double(-i-7)*86400),km:10,used:2.5)
        }
        let short=CommuteProfile(months:[],observations:observations)
        let older=CommuteProfile(months:[],observations:observations,before:now.addingTimeInterval(-14*86400))
        precondition(short.reference(temperature:nil).rate==25)
        precondition(older.reference(temperature:nil).bucket.count==4 && older.reference(temperature:nil).rate==nil)
        precondition(short.comparisonRate(2)==nil)
        var sampleTimes=[String](),hours=[String]()
        for day in -14...1 {
            let d=CommuteWeather.day(now.addingTimeInterval(Double(day)*86400))
            sampleTimes.append(d)
            for h in 0..<24 {hours.append(d+String(format:"T%02d:00",h))}
        }
        let fmt=DateFormatter()
        fmt.locale=Locale(identifier:"en_US_POSIX");fmt.timeZone=CommuteWeather.zone;fmt.dateFormat="yyyy-MM-dd'T'HH:mm"
        var weather:[String:Any]=[
            "timezone":"Asia/Shanghai","utc_offset_seconds":28800,
            "current_units":["temperature_2m":"°C"],"daily_units":["temperature_2m_mean":"°C"],
            "hourly_units":["temperature_2m":"°C"],"current":["time":fmt.string(from:now),"temperature_2m":4],
            "hourly":["time":hours,"temperature_2m":Array(repeating:6,count:384)],
            "daily":["time":sampleTimes,"temperature_2m_mean":Array(repeating:5,count:16)]]
        func decode() -> CommuteWeather? {CommuteWeather.decode(try! JSONSerialization.data(withJSONObject:weather),now:now)}
        let valid=decode()!
        precondition(valid.outside(at:now,now:now)==4 && valid.outside(at:now.addingTimeInterval(3600),now:now)==6)
        precondition(valid.outside(at:now,now:now.addingTimeInterval(6000))==nil)
        weather["timezone"]="UTC"
        precondition(decode()==nil && CommuteWeather.decode(Data(),now:now)==nil)
        print("PASS capacity, no baseline overlap, weather opt-in and invalid responses")
    }
}
