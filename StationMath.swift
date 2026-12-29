import Foundation
import CoreLocation

struct StationEnergy {
    let soc: Double
    let kmPerPercent: Double
    let reserve: Double
    let capacity:Double
    let parked: Bool

    init?(soc: Double, kmPerPercent: Double, reserve: Double, parked: Bool = false, capacity:Double) {
        guard (10...250).contains(capacity) else {return nil}
        self.capacity=capacity
        guard (0...100).contains(soc), kmPerPercent.isFinite, kmPerPercent > 0, (0...100).contains(reserve) else { return nil }
        self.soc = soc
        self.kmPerPercent = kmPerPercent
        self.reserve = reserve
        self.parked = parked
    }

    func arrival(_ roadMeters: Double) -> Double? {
        guard roadMeters.isFinite, roadMeters >= 0 else { return nil }
        let remaining = soc - roadMeters / 1000 / kmPerPercent
        return remaining.isFinite ? remaining : nil
    }
}

enum StationMath {
    static func percent(_ value: Double, reserve: Double) -> String {
        let digits = reserve * 10 == (reserve * 10).rounded() ? 1 : 2
        return value.formatted(.number.precision(.fractionLength(0...digits)).rounded(rule: .down)) + "%"
    }

    private static func degrees(_ value: Double) -> String {
        String(format: "%.7f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func link(_ host: String, _ fields: [(String, String)]) -> URL? {
        var parts = URLComponents()
        parts.scheme = "iosamap"
        parts.host = host
        parts.queryItems = [URLQueryItem(name: "sourceApplication", value: "ZeekrOwnerJournal")]
            + fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    static func routeURL(name: String, destination: CLLocationCoordinate2D) -> URL? {
        guard CLLocationCoordinate2DIsValid(destination), destination.latitude != 0 || destination.longitude != 0 else { return nil }
        return link("path", [("dlat", degrees(destination.latitude)), ("dlon", degrees(destination.longitude)),
                             ("dname", name), ("dev", "1"), ("t", "0"), ("m", "0")])
    }

    static func searchURL(center: CLLocationCoordinate2D?, radius: Double, filter: StationFilter) -> URL? {
        searchURL(name: filter.keyword, center: center, radius: radius)
    }

    static func placeURL(_ station: NearbyStation) -> URL? {
        let name = station.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return searchURL(name: name, center: station.coordinate, radius: 500)
    }

    private static func searchURL(name: String, center: CLLocationCoordinate2D?, radius: Double) -> URL? {
        var fields = [("name", name), ("dev", "1")]
        if let center {
            guard CLLocationCoordinate2DIsValid(center), center.latitude != 0 || center.longitude != 0, radius.isFinite, radius > 0 else { return nil }
            // 用 WGS-84 在中心点的局部曲率近似米制范围，单个矩形在日期变更线处截断。
            let phi = center.latitude * .pi / 180, e2 = 0.00669437999014
            let m = 1 - e2 * sin(phi) * sin(phi)
            let delta = radius * sqrt(m) / 6_378_137 * 180 / .pi
            let dy = delta * m / (1 - e2), dx = delta / cos(phi)
            guard abs(center.latitude) + dy < 90 else { return nil }
            fields += [("lat1", degrees(center.latitude + dy)), ("lon1", degrees(max(-180, center.longitude - dx))),
                       ("lat2", degrees(center.latitude - dy)), ("lon2", degrees(min(180, center.longitude + dx)))]
        }
        return link("poi", fields)
    }
}
