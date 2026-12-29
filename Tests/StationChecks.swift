// macOS 26+, no server, vehicle or MapKit requests.
// xcrun swiftc StationMath.swift StationPlan.swift NearbySearch.swift Tests/StationChecks.swift -o /tmp/StationChecks && /tmp/StationChecks
import MapKit

@main enum StationChecks {
    @MainActor static func main() async {
        let center = CLLocationCoordinate2D(latitude: 30, longitude: 120)
        func poi(_ name: String, _ north: Double, ev: Bool = true) -> MKMapItem {
            let location = CLLocation(latitude: 30 + north * 0.001, longitude: 120)
            let marker = MKMapItem(location: location, address: MKAddress(fullAddress: "示例路\n一号", shortAddress: nil))
            marker.name = name
            if ev { marker.pointOfInterestCategory = .evCharger }
            return marker
        }
        func run(_ list: [MKMapItem], _ filter: StationFilter = .usual) -> [NearbyStation] {
            NearbySearch.filtered(list, center: center, radius: 3000, filter: filter)
        }
        let selfSite = poi("极氪自营极充站", 6)
        let near = poi("极氪超充站", 2)
        let brandOnly = run([near])
        precondition(!brandOnly[0].selfOperatedLabel)
        precondition(StationFilter.usual.supplements(for: brandOnly, wide: false) == [.zeekr, .star, .teld])
        let partner = [poi("极氪非自营充电站", 4), poi("非极氪自营充电站", 1), poi("极氪合作充电站", 2)]
        precondition(run(partner).isEmpty && run(partner, .zeekr).allSatisfy { $0.partnerLabel && !$0.selfOperatedLabel })
        let aliases = [poi("STAR Charge ·（江湾站）", 1), poi("星星充电（江湾）", 3),
                       poi("星星充电 (江湾)", 3.01), poi("ＴＥＬＤ", 2, ev: false)]
        precondition(run(aliases).map(\.brand) == [.star, .teld, .star])
        precondition(run([poi("星星充电电瓶车充电站", 2), poi("特来电手机充电站", 1),
                          poi("极氪体验店", 2, ev: false), poi("星星充电总部", 4, ev: false)]).isEmpty)
        let recent = run([poi("浩瀚能源极充站", 1), poi("浩瀚能源公共充电站", 2)])
        precondition(recent.count == 1 && recent[0].brand == .zeekr && !recent[0].selfOperatedLabel)
        let labelled = run([poi("浩瀚能源（原极氪能源）超级充电站（滨江极充站）", 1),
                            poi("星星充电汽车充电站（示例广场直流充电站）", 2),
                            poi("特来电汽车充电站（特来电广场交流充电站）", 3)])
        precondition(labelled.map(\.listName) == ["浩瀚能源 · 滨江极充站", "星星充电 · 示例广场直流充电站", "特来电 · 广场交流充电站"])
        precondition(labelled.map(\.chargingLabel) == ["极充", "直流", "交流"])
        precondition(labelled[0].name.contains("原极氪能源") && labelled.allSatisfy { $0.parkingLevel == nil })
        let garage = run([poi("星星充电地下二层", 2), poi("特来电 B2层", 1), poi("极氪充电站 · 负三层B3-076", 3)])
        precondition(garage.map(\.parkingLevel) == ["B2","地下二层","负三层"])
        precondition(run([poi("特来电 · B301室", 4)]).first?.parkingLevel == nil)
        let crowd = (1...24).map { poi("星星充电 \($0)", Double($0) / 10) } + [selfSite, poi("特来电充电站", 7)]
        let hits = run(crowd)
        precondition(hits.count == 20 && Set(hits.compactMap(\.brand)) == Set(StationFilter.preferred))
        precondition(hits == run(crowd.reversed()))
        precondition(StationFilter.usual.supplements(for: hits, wide: false).isEmpty)
        precondition(StationFilter.usual.supplements(for: hits, wide: true) == StationFilter.preferred)
        precondition(StationFilter.usual.supplements(for: run([selfSite, near]), wide: false) == [.star, .teld])
        precondition(StationFilter.star.supplements(for: hits, wide: false) == [.star])
        precondition(StationFilter.all.supplements(for: hits, wide: false).isEmpty)
        precondition(StationFilter.all.supplements(for: [], wide: false) == [.all])
        print("PASS brand gaps, partner exclusion, noisy names, radius and 20-site diversity")

        let stations = run([selfSite, near, poi("星星充电", 8), poi("特来电", 9)])
        var plan = StationPlan()
        plan.load(stations, filter: .usual)
        let ordered = plan.queue
        precondition(ordered.map(\.brand) == [.zeekr, .star, .teld])
        precondition(ordered[0].selfOperatedLabel && ordered[0] == stations[1])
        func path(_ m: Double, _ s: Double) -> StationRoute? {
            StationRoute(distance: m, seconds: s, polyline: MKPolyline(coordinates: [center, ordered[0].coordinate], count: 2))
        }
        for invalid in [Double.nan, .infinity, -.infinity, 0, -1] {
            precondition(path(invalid, 10) == nil && path(10, invalid) == nil)
            precondition(StationEnergy(soc: 12, kmPerPercent: invalid, reserve: 0, capacity:95) == nil)
        }
        for invalid in [Double.nan, .infinity, -.infinity, -1, 101] {
            precondition(StationEnergy(soc: invalid, kmPerPercent: 4, reserve: 10, capacity:95) == nil)
            precondition(StationEnergy(soc: 10, kmPerPercent: 4, reserve: invalid, capacity:95) == nil)
        }
        let normal = StationEnergy(soc: 16, kmPerPercent: 4, reserve: 15.5, capacity:95)!
        precondition(normal.arrival(400)! == 15.9 && normal.arrival(400)! >= normal.reserve)
        precondition(normal.arrival(2000)! == normal.reserve && normal.arrival(2001)! < normal.reserve)
        precondition(normal.arrival(64000)! == 0 && normal.arrival(64001)! < 0)
        precondition(normal.arrival(-1) == nil && normal.arrival(.nan) == nil && normal.arrival(.infinity) == nil)
        plan.finish(ordered[0], route: path(5600, 1080))
        plan.finish(ordered[1], route: path(1800, 420))
        plan.finish(ordered[2], route: path(2400, 600))
        precondition(plan.selected == ordered[0] && plan.current?.minutes == 18 && plan.count == 3)
        precondition(plan.order(driving: true) == [2,3,1,0] && plan.order(driving: false) == [0,1,2,3])
        precondition(plan.alternative(normal)?.label == "3 号到站约 " + StationMath.percent(15.55, reserve: 15.5))
        precondition(plan.alternative(StationEnergy(soc: 40, kmPerPercent: 4, reserve: 15, capacity:95)!)?.label == "选 3 号驾车约省 11 分钟")
        precondition(plan.alternative(StationEnergy(soc: 1, kmPerPercent: 4, reserve: 15, capacity:95)!) == nil)
        plan.select(ordered[1])
        precondition(plan.next == nil && plan.current?.minutes == 7 && plan.alternative(normal) == nil)
        plan.clear(keepRoutes: true)
        plan.load(stations, filter: .usual)
        precondition(plan.count == 3 && plan.next == nil)
        plan.clear()
        precondition(plan.stations.isEmpty && plan.routes.isEmpty && plan.selected == nil)
        print("PASS route timing, cross-river alternative, fractional reserve, invalid numbers, cache clearing")

        plan.load(stations, filter: .usual)
        plan.select(stations[0])
        plan.select(ordered[0])
        precondition(!plan.queue.contains(stations[0]))
        plan.select(stations[0])
        plan.finish(ordered[0], route: path(200, 60))
        precondition(plan.next == stations[0] && plan.count == 0 && plan.current == nil)
        plan.finish(stations[0], route: nil)
        precondition(plan.next == ordered[0] && plan.current == nil && plan.failed.contains(stations[0].id))
        plan.select(stations[0], retry: true)
        plan.finish(stations[0], route: path(650, 61))
        precondition(plan.current?.minutes == 2 && !plan.failed.contains(stations[0].id))
        plan.finish(ordered[0], route: nil, throttled: true)
        plan.select(ordered[2])
        precondition(plan.limited && plan.next == nil && plan.count == 1)
        plan.clear()
        precondition(!plan.limited && plan.failed.isEmpty && plan.queue.isEmpty)
        let name = "极氪 &+金沙#1&slat=12%23"
        let target = StationMath.routeURL(name: name, destination: center)!
        let components = URLComponents(url: target, resolvingAgainstBaseURL: false)!
        let args = Dictionary(uniqueKeysWithValues: components.queryItems!.map { ($0.name, $0.value!) })
        precondition(components.scheme == "iosamap" && components.host == "path" && components.fragment == nil)
        precondition(args.count == 7 && args["dname"] == name && args["slat"] == nil && args["slon"] == nil && args["dev"] == "1")
        let originless = StationMath.searchURL(center: nil, radius: 3000, filter: .star)!
        precondition(originless.host == "poi" && !originless.absoluteString.contains("lat"))
        let invalid = CLLocationCoordinate2D(latitude: 0, longitude: 0)
        precondition(StationMath.routeURL(name: name, destination: invalid) == nil)
        precondition(StationMath.searchURL(center: invalid, radius: 3000, filter: .all) == nil)
        precondition(NearbySearch.filtered(crowd, center: invalid, radius: 3000, filter: .all).isEmpty)
        withUnsafeCurrentTask { $0?.cancel() }
        do { _ = try await NearbySearch.route(from: invalid, to: ordered[1]); preconditionFailure() }
        catch is CancellationError {} catch { preconditionFailure() }
        let garagePair = run([poi("星星充电汽车充电站（江湾交流充电站）", 1),
                              poi("星星充电汽车充电站（江湾直流充电站）", 1.01),
                              poi("特来电超充站", 2), selfSite])
        plan.load(garagePair, filter: .usual)
        precondition(plan.queue.contains(garagePair[1]) && !plan.queue.contains(garagePair[0]))
        precondition(garagePair[0].slowOnly && !garagePair[1].slowOnly)
        let distant = run([poi("星星充电江湾交流充电站", 1), poi("星星充电江湾直流充电站", 3)])
        precondition(NearbySearch.candidates(distant, filter: .star).first == distant.first)
        precondition(NearbySearch.candidates(garagePair.filter { $0.brand == .star }, filter: .star).count == 2)
        let close = plan.pins(scale: 2, zoomed: true)
        precondition(close.contains { $0.index == 1 } && !close.contains { $0.index == 0 })
        let detail = plan.pins(scale: 0.05, zoomed: true)
        precondition(detail.count == garagePair.count)
        plan.select(garagePair[0])
        precondition(plan.pins(scale: 2, zoomed: true).first?.index == 0)
        plan.finish(garagePair[0], route: path(200, 60))
        plan.select(garagePair[1])
        plan.finish(garagePair[1], route: path(1800, 420))
        precondition(plan.alternative(normal) == nil)
        plan.clear()
        print("PASS co-located AC/DC priority, pin overlap, zoom recovery and alternative")
        let now = Date(), picked = stations[0]
        let hint = StationReturn(picked, origin: center, now: now)
        let match = hint.match(in: stations.reversed(), origin: center, now: now.addingTimeInterval(100))
        precondition(match == picked)
        precondition(hint.match(in: stations, origin: ordered[0].coordinate) == nil)
        precondition(hint.match(in: [picked, picked], origin: center) == nil)
        precondition(hint.match(in: ordered, origin: center) == nil)
        precondition(hint.match(in: stations, origin: center, now: now.addingTimeInterval(301)) == nil)
        precondition(hint.match(in: stations, origin: center, now: now.addingTimeInterval(-1)) == nil)
        plan.load(stations, filter: .usual, resume: match)
        precondition(plan.next == picked && plan.queue.count == 3 && plan.selected == picked)
        print("PASS app return re-matches only one fresh station at the same origin")
        print("PASS supersession, retry, throttling, native URL escaping and pre-cancellation")
    }
}
