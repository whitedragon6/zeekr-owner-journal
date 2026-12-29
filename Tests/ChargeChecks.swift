import MapKit

@main enum ChargeChecks {
    @MainActor static func main() throws {
        let now = ISO8601DateFormatter().date(from: "2026-05-05T16:15:00Z")! // Shanghai, May 6
        func frame(_ soc: Double, _ secondsAgo: Int, ac: Bool = false, km: Double = 120, speed: Double = 0) -> TelemetryFrame {
            let at = now.addingTimeInterval(Double(-secondsAgo))
            let values: [String: Double] = ["chargeLevel": soc, "odometer": km, "speed": speed,
                "statusOfChargerConnection": ac ? 3 : 0, "dcDcConnectStatus": ac ? 0 : 1,
                "gearAutoStatus": 0, "chargerState": 2, "disChargeConnectStatus": 0]
            return TelemetryFrame(at: at, checked: at, values: TelemetryFrame.keys.map { values[$0] })
        }
        let mixed = [frame(40, 360, ac:true),frame(42, 270, ac:true),frame(43, 180),frame(47, 90)]
        let split = ChargingObservation(frames: mixed, now: now)
        precondition(split.segments.map(\.count) == [2,2] && split.segments.map(\.direct) == [true,false])
        precondition(split.seconds == 180 && abs(split.nominalKWh(95) - 5.7) < 1e-8)
        precondition(abs(split.nominalKWh(75) - 4.5)<1e-8)
        for invalid in [Double.nan,0,9,251,Double.infinity] {
            precondition(StationEnergy(soc:30,kmPerPercent:4,reserve:10,capacity:invalid)==nil)
        }
        let a = [frame(60, 780),frame(70, 600),frame(75, 480),frame(80, 180)]
        let b = [frame(60, 3600),frame(70, 3300),frame(75, 3120),frame(80, 2700)]
        let duplicate = TelemetryFrame(at: a[1].at, checked: now, values: a[1].values)
        let history = ChargeHistory(frames: Array((a + b + [duplicate]).reversed()), bills: [], now: now)
        let sample = history.duration(direct: true, from: 70, to: 80)
        precondition(sample?.count == 2 && sample?.minutes == 9)
        precondition(history.duration(direct: true, from: 75, to: 80)?.minutes == 6)
        precondition(history.duration(direct: true, from: 72.5, to: 80)?.minutes == 8)
        precondition(history.duration(direct: false, from: 70, to: 80) == nil)
        precondition(history.duration(direct: true, from: 70, to: 90) == nil)
        precondition(history.duration(direct: true, from: 59.9, to: 75) == nil)
        precondition(history.duration(direct: true, from: 79.5, to: 80) == nil)
        for invalid in [[frame(68,600)], [frame(55,180)], [frame(75,480,speed:1)], [frame(75,480,km:135)]] {
            let data = ChargeHistory(frames: a + b + invalid, bills: [], now: now)
            precondition(data.duration(direct: true, from: 65, to: 80) == nil)
        }
        let gap = [frame(60,1800),frame(71,900),frame(80,450)]
        let old = (0...3).map { frame(Double(60 + $0*10), 31*86400 - $0*300) }
        let lone = ChargeHistory(frames: gap + old + b, bills: [], now: now)
        precondition(lone.duration(direct: true, from: 60, to: 80) == nil)
        print("PASS split AC/DC, interpolation, non-linear taper, no extrapolation, duplicate, conflict, old, gap and sparse samples")

        func bill(_ id: String, _ paid: Double, _ power: Double?, day: String = "2026-05-06",
                  kind: String = "公充", estimated: Bool = false) -> LedgerItem {
            LedgerItem(id: id, date: day, kind: kind, amount: paid, estimated: estimated, energy: power)
        }
        let receipts = [bill("1",20,20),bill("2",60,30,day:"2026-02-06"),
                        bill("old",20,1,day:"2026-02-05"),bill("notyet",5,1,day:"2026-05-07"),
                        bill("wrong",5,1,day:"2026-02-30"),bill("home",10,10,kind:"家充"),
                        bill("est",30,12,estimated:true),bill("nil",2,nil),bill("zero",5,0),
                        bill("bad", .nan, 2),bill("inf",1,.infinity),bill("negative",-1,10),
                        bill("repeat",10,2),bill("repeat",10,2)]
        let priced = ChargeHistory(frames: a + b, bills: receipts, now: now)
        precondition(priced.price?.count == 2 && priced.price?.perKWh == 1.6)
        precondition(history.price == nil)
        let points = [CLLocationCoordinate2D(latitude: 30, longitude:120), CLLocationCoordinate2D(latitude:30.001,longitude:120)]
        let route = StationRoute(distance: 2_000, seconds: 301, polyline: MKPolyline(coordinates: points, count: 2))!
        func estimate(_ target: Double, soc: Double = 70.5, type: String? = "直流") -> ChargeEstimate? {
            let car = StationEnergy(soc: soc, kmPerPercent: 4, reserve: 15, capacity:95)!
            return ChargeEstimate(energy: car, target: target, route: route, type: type, history: priced)
        }
        let quote = estimate(80)!
        precondition(quote.arrival == 70 && quote.netKWh == 9.5 && quote.usableKM == 260 && quote.addedKM == 40 && quote.totalMinutes == 15)
        precondition(abs(quote.cost! - 15.2) < 0.0001)
        precondition(estimate(80, type:"极充")?.duration?.minutes == 9)
        precondition(estimate(80, type:"交流")?.duration == nil)
        precondition(estimate(80, type:"交直流")?.duration == nil && estimate(80, type:nil)?.duration == nil)
        precondition(estimate(50)?.netKWh == 0 && estimate(50)?.usableKM == 220 && estimate(50)?.totalMinutes == 6)
        precondition(estimate(80,soc:0.1) == nil && estimate(-1) == nil && estimate(101) == nil && estimate(.nan) == nil)
        precondition(estimate(100)?.totalMinutes == nil)
        print("PASS 90 Shanghai calendar days, paid weighted public receipts, duplicate exclusion, actual arrival, total time and low SOC")


        let other = [frame(60, 6000, ac:true), frame(65, 5400, ac:true), frame(70, 4800, ac:true),
                     frame(75, 4200, ac:true),frame(80, 3600+10, ac:true),
                     frame(60, 9500, ac:true),frame(65,8900, ac:true),frame(70,8300, ac:true),
                     frame(75,7700, ac:true),frame(80,7100, ac:true)]
        let personal = ChargeHistory(frames: a + b + other, bills: receipts, now: now)
        let acSpot = NearbyStation(name:"星星充电交流站", address:"", coordinate:points[0], meters:500)
        let dcSpot = NearbyStation(name:"特来电直流站", address:"", coordinate:points[1], meters:600)
        let car = StationEnergy(soc:70.5,kmPerPercent:4,reserve:15, capacity:95)!
        var plan = StationPlan()
        plan.load([acSpot,dcSpot],filter:.all)
        let acRoute = StationRoute(distance:2_000,seconds:120,polyline:route.polyline)!
        plan.finish(acSpot,route:acRoute)
        plan.finish(dcSpot,route:route)
        let complete = plan.chargingOptions(energy:car,target:80,history:personal)
        precondition(complete.map(\.station) == [dcSpot, acSpot])
        precondition(complete.map { $0.estimate?.totalMinutes } == [15,22])
        precondition(plan.waitDifference(complete,reserve:15)?.minutes == 7)
        precondition(plan.waitDifference(complete,reserve:71) == nil)
        precondition(plan.selected == acSpot)
        let sparse = plan.chargingOptions(energy:car,target:80,history:priced)
        precondition(sparse.map(\.station) == [acSpot, dcSpot] && plan.waitDifference(sparse,reserve:15) == nil)
        let empty = plan.chargingOptions(energy:nil,target:80,history:personal)
        precondition(empty.allSatisfy { $0.estimate == nil } && plan.waitDifference(empty,reserve:15) == nil)
        let enough = plan.chargingOptions(energy:car,target:69,history:personal)
        precondition(enough.allSatisfy { $0.estimate?.netKWh == 0 } && plan.waitDifference(enough,reserve:15) == nil)
        let next = RouteEstimate(km:185,round:true,soc:70.5,rate:4,reserve:15)
        precondition(next.goal == 100 && next.enRoute == 8)
        let single = RouteEstimate(km:185,round:false,soc:70.5,rate:4,reserve:15)
        precondition(single.goal == 62 && single.enRoute == 0)
        print("PASS faster total vs shorter drive, stable selection, break-even, sparse fallback, reserve, round trip")

        let low = estimate(80, soc: 5)!
        precondition(low.addedKM == 260 && low.usableKM == 260 && estimate(65)?.addedKM == 0)
        let last = a.last!.at
        let live = ChargingObservation.current(b + a, at: last)
        precondition(live?.seconds == 600 && live?.initial == 60 && live?.final == 80 && live?.direct == true)
        precondition(ChargingObservation.current(b + a, at: b.last!.at) == nil)
        precondition(ChargingObservation.current(a + [frame(82, 60, ac: true)], at: now.addingTimeInterval(-60)) == nil)
        precondition(ChargingObservation.current(a + [frame(77, 180)], at: last) == nil)
        precondition(ChargingObservation.current([frame(25, 820),frame(41, 25)], at: now.addingTimeInterval(-25)) == nil)
        precondition(ChargingObservation.current([frame(25, 110)], at: now.addingTimeInterval(-110)) == nil)
        func clock(_ elapsed: Double, _ minutes: Int? = 15) -> ChargeClock {
            ChargeClock(at: now, minutes: minutes, now: now.addingTimeInterval(elapsed))
        }
        let end = now.addingTimeInterval(900)
        precondition(clock(0) == .counting(minutes:15, end:end))
        precondition(clock(60) == .counting(minutes:14, end:end))
        precondition(clock(180) == .counting(minutes:12, end:end))
        precondition(clock(181) == .historical(15))
        precondition(clock(60,1) == .awaitingReport && clock(900) == .awaitingReport)
        precondition(clock(-1) == .missing && clock(901) == .missing)
        precondition(clock(0,0) == .missing && clock(0,nil) == .missing && clock(0,2046) == .missing)
        print("PASS continuous observation only, countdown anchored to vehicle time, pause, expired, invalid and unknown")

        func label(_ text: String) -> String? {
            NearbyStation(name: text, address:"", coordinate:points[0], meters:85).gunMarking
        }
        precondition(label("特来电（单枪额定功率 １８０ kW）") == "单枪额定功率180kW")
        precondition(label("单枪最大功率120千瓦") == "单枪最大功率120千瓦")
        for other in ["总功率480kW","单枪功率99kWh","单枪功率60kW·h","480kW超充站","非单枪功率180kW","快充","单枪功率60kW/120kW","单枪功率0kW"] {
            precondition(label(other) == nil, other)
        }
        print("PASS only explicit single-gun nameplate text, no station total inference")
        let name = "极氪 &+站%#2&lon=5"
        let station = NearbyStation(name: name, address: "private-test", coordinate: points[1], meters: 100)
        let url = StationMath.placeURL(station)!
        let components = URLComponents(url: url, resolvingAgainstBaseURL:false)!
        let params = Dictionary(uniqueKeysWithValues: components.queryItems!.map { ($0.name, $0.value!) })
        precondition(components.scheme == "iosamap" && components.host == "poi" && components.fragment == nil)
        precondition(Set(params.keys) == ["sourceApplication","name","lat1","lat2","lon1","lon2","dev"])
        precondition(params["dev"] == "1" && params["name"] == name && !url.absoluteString.contains("private-test"))
        precondition(abs((Double(params["lat1"]!)! + Double(params["lat2"]!)!)/2-points[1].latitude) < 0.000001)
        precondition(StationMath.placeURL(NearbyStation(name: "",address: "",coordinate: points[0],meters: 0)) == nil)
        print("PASS scoped Gaode station query, escaping and no car origin")
    }
}
