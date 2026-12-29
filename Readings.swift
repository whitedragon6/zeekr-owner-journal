import Foundation

struct CarReading: Codable, Equatable, Sendable {
    let at: Date
    let checked: Date
    let soc: Double
    let range: Double?
    let odometer: Double?

    // Keep one display rule across both screens, the charge card and VoiceOver.
    // All driving and range calculations still use the original measurement.
    var batteryText:String {soc.formatted(.number.precision(.fractionLength(0...1)))+"%"}
}

enum VehicleLinkError: Error {
    case invalid, storage, offline, unpaired, empty, expired, cancelled
    var positionMessage:String {
        switch self {
        case .unpaired:return "请先连接手机直采。"
        case .expired:return "手机直采暂不可用，请在同步详情检查授权和重试时间。"
        case .empty:return "本次上报没有可信位置。"
        case .invalid:return "位置或上报时间未通过校验。"
        case .storage:return "设备已锁定，请解锁后再试。"
        case .cancelled:return "读取已取消。"
        case .offline:return "暂时无法读取位置，请检查网络或稍后重试。"
        }
    }
}

// A stream belongs to a single source and vehicle. Manual readings and demo fixtures
// never become automatic samples, including after restoring an older backup.
struct SyncedVehicle: Codable {
    let vehicle: String
    let issued: Date
    let received: Date
    let readings: [CarReading]
    let tyres: [Double]?
    let cabin: Double?
    let signals: [String: Double]?
    var lastQueueGap:Date?
    var frames:[TelemetryFrame]?
    var remoteClimate:Bool?

    init(batch: OwnerBatch, previous: SyncedVehicle?, now: Date) throws {
        guard let end=batch.readings.last else {throw OwnerFeed.Issue.damaged}
        if let previous, let last=previous.readings.last {
            guard previous.vehicle==batch.vehicle else {throw OwnerFeed.Issue.different}
            guard batch.issued>=previous.issued, end.at>=last.at, end.checked>=last.checked else {
                throw OwnerFeed.Issue.clock
            }
        }
        // Both feeds deliver time-ordered samples. Keep the untouched prefix,
        // then merge only the overlapping tail, including holes in older snapshots.
        let history=previous?.readings ?? []
        let incoming=batch.readings
        guard zip(incoming,incoming.dropFirst()).allSatisfy({$0.at < $1.at}) else {
            throw OwnerFeed.Issue.damaged
        }
        let first=incoming[0].at
        var start=history.count
        while start>0 && history[start-1].at>=first {start-=1}
        var i=start
        var tail=[CarReading]()
        tail.reserveCapacity(incoming.count)
        for point in incoming {
            while i<history.count && history[i].at<point.at {
                tail.append(history[i])
                i+=1
            }
            if i<history.count && history[i].at==point.at {
                let last=history[i]
                guard point.soc==last.soc, point.checked>=last.checked,
                      last.range==nil || last.range==point.range,
                      last.odometer==nil || last.odometer==point.odometer else {throw OwnerFeed.Issue.damaged}
                i+=1
            }
            tail.append(point)
        }
        let limit=60000
        if tail.count>=limit {
            readings=Array(tail.suffix(limit))
        } else {
            let lower=max(0,start+tail.count-limit)
            readings=Array(history[lower..<start]+tail)
        }
        if batch.vehicle.hasPrefix("phone-"),let previous,
           let prior=previous.readings.last(where:{$0.odometer != nil})?.odometer {
            guard incoming.allSatisfy({p in p.at < (previous.readings.last?.at ?? .distantPast) || (p.odometer ?? prior)>=prior})
            else {throw OwnerFeed.Issue.clock}
        }
        lastQueueGap=previous?.lastQueueGap
        vehicle=batch.vehicle
        issued=batch.issued
        received=now
        tyres=batch.tyres
        cabin=batch.cabin
        signals=batch.signals
        remoteClimate=batch.remoteClimate
        if batch.vehicle.hasPrefix("phone-"), let samples=batch.frames {
            // Only append new reports or replace the last partial reply. Do not
            // turn a resumed Mac journal or a manual observation into telemetry.
            var saved=previous?.frames ?? []
            for item in samples where item.at >= (saved.last?.at ?? .distantPast) {
                if saved.last?.at==item.at {saved.removeLast()}
                saved.append(item)
            }
            frames=Array(saved.suffix(10080))
        }
    }
}

// A compact history for estimating charge duration and short trips. Keys are
// append-only. Identification, location, locks and cabin details stay out.
struct TelemetryFrame: Codable, Equatable, Sendable {
    let at: Date
    let checked: Date
    let values: [Double?]
    static let keys = [
        "chargeLevel","distanceToEmptyOnBatteryOnly","odometer","speed","gearAutoStatus",
        "statusOfChargerConnection","dcDcConnectStatus","chargerState","disChargeConnectStatus",
        "chargeIAct","chargeUAct","dcChargePileUAct","dcChargePileIAct","disChargeIAct","disChargeUAct",
        "timeToFullyCharged"
    ]
    private static let slots = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })

    subscript(_ name: String) -> Double? {
        guard let index = Self.slots[name], values.indices.contains(index) else { return nil }
        return values[index]
    }

    init(at:Date,checked:Date,values:[Double?]) {
        self.at=at;self.checked=checked;self.values=values
    }
    init(point:CarReading, fields:[String:Double]?) {
        var compact=fields ?? [:]
        compact["chargeLevel"]=point.soc
        compact["distanceToEmptyOnBatteryOnly"]=point.range
        compact["odometer"]=point.odometer
        self.init(at:point.at,checked:point.checked,values:Self.keys.map{compact[$0]})
    }
    func old(_ now: Date) -> Bool {at>checked || checked>now || now.timeIntervalSince(at)>900}
    func chargingState(at now: Date) -> (connected:Bool,charging:Bool)? {
        guard !old(now) else {return nil}
        let fields=Dictionary(uniqueKeysWithValues:Self.keys.compactMap{k in self[k].map{(k,$0)}})
        guard let state=Self.connection(fields) else {return nil}
        if state.connected && (self["speed"] != 0 || self["gearAutoStatus"] != 0) {return nil}
        return state
    }
    func chargingWhenSampled() -> Bool? {chargingState(at:checked)?.charging}
    var powerLabel:String {
        guard let state=chargingState(at:Date()) else {return "连接与充电待确认"}
        if state.charging {return "已连接 · 充电中"}
        return state.connected ? "已连接 · 未充电":"未检测到连接"
    }

    static func connection(_ fields:[String:Double]) -> (connected:Bool,charging:Bool)? {
        guard let ac=fields["statusOfChargerConnection"],let dc=fields["dcDcConnectStatus"],
              let state=fields["chargerState"],fields["disChargeConnectStatus"]==0,
              [0,1,2,3].contains(ac),[0,1,3,4,5].contains(dc),ac==0 || dc==0 else {return nil}
        let active=[2,15,16,24,28].contains(state)
        let connected=ac != 0 || dc != 0
        guard active || [0,1,3,4,6,25,26].contains(state),
              connected || state==0, ac==0 || (ac==3)==active,
              (fields["disChargeIAct"] ?? 0)==0,(fields["disChargeUAct"] ?? 0)==0 else {return nil}
        let a=fields["chargeIAct"],v=fields["chargeUAct"]
        let dcA=fields["dcChargePileIAct"],dcV=fields["dcChargePileUAct"]
        guard [a,v,dcA,dcV].compactMap({$0}).allSatisfy({(0...2000).contains($0)}) else {return nil}
        if dc==0 && ((dcA ?? 0)>0 || (dcV ?? 0)>0) {return nil}
        if !connected && (v ?? 0)>0 {return nil}
        if !active && ((a ?? 0)>0 || (dcA ?? 0)>0) {return nil}
        if active && (dc==0 ? a==0 || v==0 : dcA==0 || dcV==0) {return nil}
        return (connected,active)
    }
}
// A single verified marker. No coordinates enter the journal, samples or web bridge.
struct VehiclePoint: Sendable {
    let at: Date
    let checked: Date
    let lat: Double
    let lon: Double
    let mars: Bool

    private func formatted(_ x: Double) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), x)
    }
    var coordinateText: String { "经度 \(formatted(lon))　纬度 \(formatted(lat))" }
    var mapURL: URL? {
        var parts = URLComponents()
        parts.scheme = "iosamap"
        parts.host = "viewMap"
        parts.queryItems = [
            URLQueryItem(name: "sourceApplication", value: "ZeekrOwnerJournal"),
            URLQueryItem(name: "poiname", value: "车辆最后位置"),
            URLQueryItem(name: "lat", value: formatted(lat)),
            URLQueryItem(name: "lon", value: formatted(lon)),
            URLQueryItem(name: "dev", value: mars ? "0" : "1")
        ]
        return parts.url
    }
}
