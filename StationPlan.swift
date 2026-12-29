import MapKit

struct StationRoute {
    let distance: Double
    let seconds: TimeInterval
    let polyline: MKPolyline
    let calculated = Date()
    var minutes: Int { max(1, Int(ceil(seconds / 60))) }

    init?(distance: Double, seconds: TimeInterval, polyline: MKPolyline) {
        guard distance.isFinite, distance > 0, seconds > 0, seconds <= 86400 else { return nil }
        self.distance = distance
        self.seconds = seconds
        self.polyline = polyline
    }
}

// Short-lived UI hint only. No address, coordinates, route or map identifier survives deactivation.
struct StationReturn {
    private let hint: Int
    private let saved: Date

    init(_ station: NearbyStation, origin: CLLocationCoordinate2D, now: Date = .now) {
        hint = Self.key(station, origin)
        saved = now
    }

    func match(in stations: [NearbyStation], origin: CLLocationCoordinate2D, now: Date = .now) -> NearbyStation? {
        guard (0...300).contains(now.timeIntervalSince(saved)) else { return nil }
        let matches = stations.filter { Self.key($0, origin) == hint }
        return matches.count == 1 ? matches.first : nil
    }

    private static func key(_ station: NearbyStation, _ origin: CLLocationCoordinate2D) -> Int {
        var hash = Hasher()
        hash.combine(origin.latitude)
        hash.combine(origin.longitude)
        hash.combine(station.id)
        return hash.finalize()
    }
}

// One vehicle origin, foreground only. The map numbers never follow the displayed sort order.
@MainActor struct StationPlan {
    private(set) var stations = [NearbyStation]()
    private(set) var selected: NearbyStation?
    private(set) var routes = [String: StationRoute]()
    private(set) var failed = Set<String>()
    private(set) var queue = [NearbyStation]()
    private(set) var limited = false
    private var automatic = Set<String>()

    var next: NearbyStation? { queue.first }
    var current: StationRoute? { selected.flatMap { routes[$0.id] } }
    var count: Int { stations.filter { routes[$0.id] != nil }.count }

    mutating func clear(keepRoutes: Bool = false) {
        let recent = keepRoutes ? routes.filter { (0...300).contains(-$0.value.calculated.timeIntervalSinceNow) } : [:]
        self = Self()
        routes = recent
    }

    mutating func load(_ items: [NearbyStation], filter: StationFilter, resume: NearbyStation? = nil) {
        stations = items
        var picks = NearbySearch.candidates(items, filter: filter)
        if let resume, let match = items.first(where: { $0 == resume }) {
            picks.removeAll { $0 == match }
            picks.insert(match, at: 0)
            if picks.count > 3 { picks.removeLast() }
        }
        selected = picks.first
        automatic = Set(picks.map(\.id))
        queue = picks.filter { routes[$0.id] == nil }
    }

    mutating func select(_ station: NearbyStation, retry: Bool = false) {
        guard stations.contains(station) else { return }
        selected = station
        queue.removeAll { !automatic.contains($0.id) && $0 != station }
        if retry { failed.remove(station.id) }
        guard !limited, routes[station.id] == nil, !failed.contains(station.id) else { return }
        queue.removeAll { $0 == station }
        queue.insert(station, at: 0)
    }

    mutating func finish(_ station: NearbyStation, route: StationRoute?, throttled: Bool = false) {
        guard next == station else { return }
        queue.removeFirst()
        if throttled { limited = true; queue.removeAll() }
        if let route { routes[station.id] = route }
        else { failed.insert(station.id) }
    }

    func order(driving: Bool) -> [Int] {
        guard driving else { return Array(stations.indices) }
        return stations.indices.sorted { a, b in
            let first = routes[stations[a].id]?.seconds ?? .infinity
            let second = routes[stations[b].id]?.seconds ?? .infinity
            return first == second ? a < b : first < second
        }
    }

    struct Pin {
        let station: NearbyStation
        let index: Int
        let numbered: Bool
    }

    // A second marker must not cover the selected or compared station. Zooming reveals the rest.
    func pins(scale: Double, zoomed: Bool) -> [Pin] {
        let priority = stations.indices.filter { routes[stations[$0].id] != nil || queue.contains(stations[$0]) }
        let order = stations.indices.filter { stations[$0] == selected } +
            priority.filter { stations[$0] != selected } +
            stations.indices.filter { !priority.contains($0) && stations[$0] != selected }
        var kept = [Pin]()
        for index in order {
            let numbered = zoomed || stations.count <= 7 || priority.contains(index) || stations[index] == selected
            let point = MKMapPoint(stations[index].coordinate)
            if kept.contains(where: { pin in
                let other = MKMapPoint(pin.station.coordinate)
                let gap = (numbered ? 16.0 : 8) + (pin.numbered ? 16.0 : 8)
                return hypot(point.x - other.x, point.y - other.y) < scale * gap
            }) { continue }
            kept.append(Pin(station: stations[index], index: index, numbered: numbered))
        }
        return kept
    }

    func alternative(_ energy: StationEnergy) -> (station: NearbyStation, label: String)? {
        guard let selected, let current, let here = energy.arrival(current.distance) else { return nil }
        for index in order(driving: true) {
            let station = stations[index]
            guard station != selected, let other = routes[station.id],
                  let remaining = energy.arrival(other.distance), remaining >= energy.reserve else { continue }
            if here < energy.reserve {
                return (station, "\(index + 1) 号到站约 " + StationMath.percent(remaining, reserve: energy.reserve))
            }
            if station.slowOnly && !selected.slowOnly { continue }
            let minutes = Int((current.seconds - other.seconds) / 60)
            if minutes > 0 { return (station, "选 \(index + 1) 号驾车约省 \(minutes) 分钟") }
        }
        return nil
    }
}
