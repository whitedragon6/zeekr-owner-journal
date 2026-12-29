import MapKit

enum StationFilter: String, CaseIterable, Identifiable, Sendable {
    case usual = "三品牌", zeekr = "极氪", star = "星星充电", teld = "特来电", all = "全部"

    static let preferred: [StationFilter] = [.zeekr, .star, .teld]

    func supplements(for hits: [NearbyStation], wide: Bool) -> [Self] {
        switch self {
        case .all: return hits.isEmpty || wide ? [.all] : []
        case .usual:
            return Self.preferred.filter { brand in
                wide || !hits.contains { $0.brand == brand && (brand != .zeekr || $0.selfOperatedLabel) }
            }
        default: return [self]
        }
    }

    var id: String { rawValue }
    var keyword: String {
        switch self {
        case .usual, .all: return "充电站"
        case .zeekr: return "极氪充电站"
        case .star: return "星星充电"
        case .teld: return "特来电充电站"
        }
    }
}

// Keep Apple's original place card on the main actor only while this search is visible.
@MainActor final class StationPlace {
    let item: MKMapItem
    init(_ item: MKMapItem) { self.item = item }
}

struct NearbyStation: Identifiable, Equatable, Sendable {
    let name: String
    let address: String
    let coordinate: CLLocationCoordinate2D
    let meters: Double
    var place: StationPlace? = nil

    var id: String { "\(coordinate.latitude),\(coordinate.longitude):\(name)" }
    fileprivate var key: String { Self.normalized(name) }
    var brand: StationFilter? {
        let text = key
        if text.hasPrefix("特来电") { return .teld }
        if text.hasPrefix("星星充电") { return .star }
        if text.contains("极氪") || text.contains("zeekr") ||
            (text.contains("浩瀚能源") && text.contains("极充站")) { return .zeekr }
        if text.contains("星星充电") || text.contains("starcharge") || text.contains("star-charge") { return .star }
        if text.contains("特来电") || name.folding(options: .widthInsensitive, locale: nil).range(of: #"(?i)(?<![a-z])teld(?![a-z])"#, options: .regularExpression) != nil { return .teld }
        return nil
    }
    var partnerLabel: Bool {
        brand == .zeekr && ["非自营","非极氪自营","非直营","合作","加盟","第三方","非自建","联营"].contains(where: key.contains)
    }
    var selfOperatedLabel: Bool { brand == .zeekr && !partnerLabel && key.contains("自营") }
    // Display only. Always hand the unabridged name and the selected marker to the map.
    var listName: String {
        guard let brand else { return name }
        let title = name.folding(options: .widthInsensitive, locale: nil)
        let prefixes = ["星星充电汽车充电站(", "特来电汽车充电站(", "浩瀚能源(原极氪能源)超级充电站(", "极氪汽车充电站("]
        guard let prefix = prefixes.first(where: title.hasPrefix), title.hasSuffix(")") else { return name }
        var place = String(title.dropFirst(prefix.count).dropLast())
        if place.hasPrefix(brand.rawValue) { place.removeFirst(brand.rawValue.count) }
        guard !place.isEmpty else { return name }
        return (prefix.hasPrefix("浩瀚能源") ? "浩瀚能源" : brand.rawValue) + " · " + place
    }
    var chargingLabel: String? {
        if key.contains("交直流") || (key.contains("直流") && key.contains("交流")) { return "交直流" }
        if key.contains("极充站") { return "极充" }
        if key.contains("超级充电") { return "超充" }
        return ["极充","超充","直流","交流","快充","慢充"].first(where: key.contains)
    }
    var slowOnly: Bool { chargingLabel == "交流" || chargingLabel == "慢充" }
    fileprivate var siteKey: String {
        Self.normalized(listName).replacingOccurrences(of: "直流|交流|快充|慢充", with: "", options: .regularExpression)
    }
    // Keep the literal wording, e.g. "单枪最大功率120kW". A site's total rating is not a gun rating.
    var gunMarking: String? {
        let text = name.folding(options: .widthInsensitive, locale: nil).filter { !$0.isWhitespace }
        let lower = text.lowercased()
        guard lower.contains("单枪"), lower.replacingOccurrences(of: "千瓦", with: "kw").components(separatedBy: "kw").count == 2,
              !lower.contains("总功率"), !lower.contains("非单枪") else { return nil }
        let pattern = #"(?i)单枪(?:额定|最大|峰值|最高)?(?:输出)?功率[:：]?[1-9][0-9]{0,3}(?:\.[0-9]{1,2})?(?:kW|千瓦)(?=$|[，,。()、]|站)"#
        guard let mark = text.range(of: pattern, options: .regularExpression) else { return nil }
        return String(text[mark])
    }
    var parkingLevel: String? {
        let raw = (name + " " + address).folding(options: .widthInsensitive, locale: nil)
        let pattern = #"(?i)(?:地下|负)\s*[一二三四五六七八九十0-9]{1,2}\s*层|(?<![a-z0-9])B[1-9](?![a-z0-9])"#
        guard let range = raw.range(of: pattern, options: .regularExpression) else { return nil }
        return raw[range].filter { !$0.isWhitespace }.uppercased()
    }
    fileprivate static func normalized(_ name: String) -> String {
        name.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace && !"·•・".contains($0) }
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct StationResults: Sendable {
    let stations: [NearbyStation]
    var partial = false
}

@MainActor
enum NearbySearch {
    static func stations(center: CLLocationCoordinate2D, radius: Double, filter: StationFilter) async throws -> StationResults {
        try Task.checkCancellation()
        guard valid(center), radius.isFinite, radius > 0 else { throw MKError(.unknown) }
        let nearby = MKLocalPointsOfInterestRequest(center: center, radius: min(radius, MKLocalPointsOfInterestRequest.maxRadius))
        nearby.pointOfInterestFilter = MKPointOfInterestFilter(including: [.evCharger])
        let local = try await query(MKLocalSearch(request: nearby), center, radius, filter)
        let missing = filter.supplements(for: local.stations, wide: radius > MKLocalPointsOfInterestRequest.maxRadius)
        // If the POI category request fails, all requested brands are queried by name below.
        // Report partial coverage when a name lookup fails, not after a successful fallback.
        var result = StationResults(stations: local.stations)
        // A generic search is often dominated by one operator. Only fill gaps, at most once per brand.
        try await withThrowingTaskGroup(of: StationResults.self) { group in
            for brand in missing {
                group.addTask {
                    try await keyword(brand, center, radius, filter)
                }
            }
            do {
                for try await batch in group {
                    result = StationResults(stations: result.stations + batch.stations, partial: result.partial || batch.partial)
                }
            } catch MKError.loadingThrottled {
                group.cancelAll()
                guard !result.stations.isEmpty else { throw MKError(.loadingThrottled) }
                result.partial = true
            }
        }
        try Task.checkCancellation()
        if result.stations.isEmpty && (local.partial || result.partial) { throw MKError(.serverFailure) }
        return StationResults(stations: merged(result.stations, filter: filter), partial: result.partial)
    }

    private static func keyword(_ brand: StationFilter, _ center: CLLocationCoordinate2D, _ radius: Double,
                                _ filter: StationFilter) async throws -> StationResults {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = brand.keyword
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(center: center, latitudinalMeters: radius * 2, longitudinalMeters: radius * 2)
        if #available(iOS 18, macOS 15, *) { request.regionPriority = .required }
        return try await query(MKLocalSearch(request: request), center, radius, filter)
    }

    private static func query(_ search: MKLocalSearch, _ center: CLLocationCoordinate2D, _ radius: Double,
                              _ filter: StationFilter) async throws -> StationResults {
        do {
            let response = try await cancellable({ try await search.start() }, cancel: { search.cancel() })
            return StationResults(stations: filtered(response.mapItems, center: center, radius: radius, filter: filter))
        } catch MKError.placemarkNotFound {
            return StationResults(stations: [])
        } catch MKError.loadingThrottled {
            throw MKError(.loadingThrottled)
        } catch {
            try Task.checkCancellation()
            return StationResults(stations: [], partial: true)
        }
    }

    static func filtered(_ items: [MKMapItem], center: CLLocationCoordinate2D, radius: Double, filter: StationFilter) -> [NearbyStation] {
        guard valid(center), radius.isFinite, radius > 0 else { return [] }
        let origin = location(center)
        let excluded = ["自行车", "电瓶车", "单车", "两轮", "二轮", "电摩", "摩托", "滑板车", "充电宝", "手机", "bike", "scooter"]
        let charging = ["充电站", "充电桩", "充换电站", "闪充站", "超级充电", "超充", "极充", "快充站", "chargingstation", "supercharger"]
        let matches = items.compactMap { item -> NearbyStation? in
            guard !item.isCurrentLocation, let name = item.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  name.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
            let key = NearbyStation.normalized(name)
            guard !["unknownlocation", "未知位置", "未知地点"].contains(key), !excluded.contains(where: key.contains) else { return nil }
            let point: CLLocation, rawAddress: String?
            if #available(iOS 26, macOS 26, *) {
                point = item.location
                rawAddress = item.address?.fullAddress ?? item.address?.shortAddress
            } else {
                guard let place = item.placemark.location else { return nil }
                point = place
                rawAddress = item.placemark.title
            }
            guard valid(point.coordinate) else { return nil }
            let text = rawAddress?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") ?? ""
            let address = NearbyStation.normalized(text) == key ? "" : text
            let distance = location(point.coordinate).distance(from: origin)
            guard distance.isFinite, distance <= radius else { return nil }
            let station = NearbyStation(name: name, address: address, coordinate: point.coordinate, meters: distance, place: StationPlace(item))
            let brand = station.brand
            let brandedCharger = item.pointOfInterestCategory == nil && (brand == .star || brand == .teld || (brand == .zeekr && key.contains("充电")))
                && !["公司", "总部", "办事处", "营业厅", "体验店"].contains(where: key.contains)
            guard item.pointOfInterestCategory == .evCharger || charging.contains(where: key.contains) || brandedCharger else { return nil }
            switch filter {
            case .all: return station
            case .usual: return brand == nil || station.partnerLabel ? nil : station
            default: return brand == filter ? station : nil
            }
        }
        return merged(matches, filter: filter)
    }

    static func merged(_ items: [NearbyStation], filter: StationFilter) -> [NearbyStation] {
        let matches = items.sorted { $0.meters == $1.meters ? $0.id < $1.id : $0.meters < $1.meters }
        var stations = [NearbyStation]()
        var byName = [String: [CLLocation]]()
        for match in matches {
            let key = match.key, point = location(match.coordinate)
            guard byName[key]?.contains(where: { $0.distance(from: point) < 30 }) != true else { continue }
            byName[key, default: []].append(point)
            stations.append(match)
        }
        guard stations.count > 20 else { return stations }
        let protected = Set(candidates(stations, filter: filter).map(\.id))
        var spare = 20 - protected.count
        return stations.filter {
            if protected.contains($0.id) { return true }
            guard spare > 0 else { return false }
            spare -= 1
            return true
        }
    }

    // Input is in straight-line order. Keep the strongest self-operated name match,
    // then a nearby station for each of the other two operators.
    static func candidates(_ stations: [NearbyStation], filter: StationFilter) -> [NearbyStation] {
        var choices = [NearbyStation]()
        // Maps sometimes split one garage into AC and DC entries. Never merge the two markers.
        func add(_ first: NearbyStation) {
            if first.slowOnly, first.brand != nil, let dc = stations.first(where: {
                $0.brand == first.brand && ($0.chargingLabel == "直流" || $0.chargingLabel == "快充") &&
                $0.siteKey == first.siteKey && !choices.contains($0) &&
                location(first.coordinate).distance(from: location($0.coordinate)) <= 100
            }) { choices.append(dc) }
            else { choices.append(first) }
        }
        if filter == .usual || filter == .zeekr, let station = stations.first(where: \.selfOperatedLabel) { add(station) }
        if filter == .usual {
            for brand in StationFilter.preferred where !choices.contains(where: { $0.brand == brand }) {
                if let station = stations.first(where: { $0.brand == brand }) { add(station) }
            }
        }
        for station in stations where choices.count < 3 && !choices.contains(station) { add(station) }
        if choices.count < 3 {
            for station in stations where choices.count < 3 && !choices.contains(station) { choices.append(station) }
        }
        return choices
    }

    static func route(from: CLLocationCoordinate2D, to: NearbyStation) async throws -> StationRoute {
        try Task.checkCancellation()
        guard valid(from), valid(to.coordinate) else { throw MKError(.directionsNotFound) }
        let request = MKDirections.Request()
        request.source = mapItem(from)
        request.destination = mapItem(to.coordinate)
        request.transportType = .automobile
        request.requestsAlternateRoutes = false
        let directions = MKDirections(request: request)
        let result = try await cancellable({ try await directions.calculate() }, cancel: { directions.cancel() })
        guard let route = result.routes.first,
              let trip = StationRoute(distance: route.distance, seconds: route.expectedTravelTime, polyline: route.polyline)
        else { throw MKError(.directionsNotFound) }
        return trip
    }

    private static func cancellable<Response>(_ operation: @MainActor () async throws -> Response,
                                              cancel: @escaping @MainActor @Sendable () -> Void) async throws -> Response {
        try Task.checkCancellation()
        let deadline = Task { @MainActor in
            try await Task.sleep(for: .seconds(6))
            try Task.checkCancellation()
            cancel()
        }
        defer { deadline.cancel() }
        do {
            let response = try await withTaskCancellationHandler(operation: operation, onCancel: {
                Task { @MainActor in cancel() }
            })
            try Task.checkCancellation()
            return response
        } catch {
            try Task.checkCancellation()
            throw error
        }
    }

    private static func valid(_ point: CLLocationCoordinate2D) -> Bool {
        CLLocationCoordinate2DIsValid(point) && (point.latitude != 0 || point.longitude != 0)
    }

    private static func location(_ point: CLLocationCoordinate2D) -> CLLocation {
        CLLocation(latitude: point.latitude, longitude: point.longitude)
    }

    private static func mapItem(_ point: CLLocationCoordinate2D) -> MKMapItem {
        if #available(iOS 26, macOS 26, *) {
            return MKMapItem(location: location(point), address: nil)
        } else {
            return MKMapItem(placemark: MKPlacemark(coordinate: point))
        }
    }
}
