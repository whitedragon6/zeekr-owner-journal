import Foundation

// Daily reports don't identify individual starts. Compare two kinds of city day
// separately, without feeding either estimate into the long-distance range model.
struct CommuteProfile {
    struct Band {
        var short=DrivingScenes.Bucket()
        var continued=DrivingScenes.Bucket()
        private var shortRates=[Double](), continuedRates=[Double]()
        mutating func add(km:Double, energy:Double) {
            if km<=20 {
                short.add(km,energy)
                shortRates.append(100*energy/km)
            } else {
                continued.add(km,energy)
                continuedRates.append(100*energy/km)
            }
        }
        func reference(_ warm:Bool,band:Int?) -> Reference {
            Reference(bucket:warm ? continued:short,band:band,rates:warm ? continuedRates:shortRates)
        }
    }
    struct Reference {
        let bucket:DrivingScenes.Bucket
        let band:Int?
        let rates:[Double]
        // Empirical middle half of daily rates, not a prediction interval.
        var middle:ClosedRange<Double>? {
            guard rate != nil,rates.count>=8 else {return nil}
            let values=rates.sorted()
            func quantile(_ p:Double)->Double {
                let index=Double(values.count-1)*p
                let a=Int(index),b=Int(ceil(index))
                return values[a]+(values[b]-values[a])*(index-Double(a))
            }
            return quantile(0.25)...quantile(0.75)
        }
        var rate:Double? {bucket.rate}
        var title:String {band.map{DrivingScenes.limits[$0]} ?? "不分温度"}
        func estimate(km:Double,soc:Double?,reserve:Double,capacity:Double) -> CommuteEstimate? {
            guard let rate else {return nil}
            return CommuteEstimate(rate:rate,km:km,soc:soc,reserve:reserve,capacity:capacity)
        }
    }
    private var groups=Array(repeating:Band(),count:3)
    private var any=Band()
    init(months:[EnergyMonth],weather:[String:Double]=[:],observations:[ShortTripCheck.Sample]=[],
         before:Date?=nil) {
        let cutoff=before.map(CommuteWeather.day)
        var records=[String:(Double,Double)]()
        for month in months {
            for sample in month.detail?.daily ?? [] {
                guard let km=sample.km,(5...50).contains(km),let minutes=sample.minutes,
                      (1...1440).contains(minutes),km*60<=minutes*25,
                      let kwh=sample.moving,kwh.isFinite,kwh>0,sample.total==nil else {continue}
                let day=month.month+String(format:"-%02d",sample.day)
                if day < (cutoff ?? "9999-12-31") {records[day]=(km,kwh)}
            }
        }
        // Prefer a complete daily report. Avoid double counting a day when
        // the same drives also arrived through the phone.
        for (day,group) in Dictionary(grouping:observations,by:{CommuteWeather.day($0.end)}) {
            guard records[day]==nil, day < (cutoff ?? "9999-12-31") else {continue}
            let km=group.reduce(0){$0+$1.km}, energy=group.reduce(0){$0+$1.used}
            if (5...50).contains(km),energy>0 {records[day]=(km,energy)}
        }
        for day in records.keys.sorted() {
            guard let (km,energy)=records[day] else {continue}
            any.add(km:km,energy:energy)
            if let t=weather[day],(-60...60).contains(t) {
                groups[DrivingScenes.band(t)].add(km:km,energy:energy)
            }
        }
    }
    func reference(temperature:Double?,continued:Bool=false) -> Reference {
        if let t=temperature,(-60...60).contains(t) {
            let band=DrivingScenes.band(t)
            let match=continued ? groups[band].continued:groups[band].short
            if match.rate != nil {return groups[band].reference(continued,band:band)}
        }
        return any.reference(continued,band:nil)
    }
    // Missing weather must not make a winter observation look anomalous.
    func comparisonRate(_ temperature:Double?) -> Double? {
        if let temperature,(-60...60).contains(temperature),
           let value=groups[DrivingScenes.band(temperature)].short.rate {return value}
        guard groups[0].short.rate != nil else {return nil}
        return groups.compactMap{$0.short.rate}.max()
    }
}

struct CommuteEstimate {
    let energy:Double
    let drop:Double
    let arrival:Double?
    let remaining:Int?
    init?(rate:Double,km:Double,soc:Double?,reserve:Double,capacity:Double) {
        guard (10...250).contains(capacity) else {return nil}
        guard (5...150).contains(rate), (1...20).contains(km),(0...100).contains(reserve) else {return nil}
        energy=km*rate/100
        drop=energy*100/capacity
        if let soc, (0...100).contains(soc) {
            arrival=soc-drop
            remaining=Int(floor(max(0,soc-reserve)*capacity/rate))
        } else { arrival=nil;remaining=nil }
    }
}

struct WarmupAdvice {
    let lead:Int?
    let cabin:Double?
    let remoteOn:Bool
    let start:Date?
    init(now:Date, departure:Date, outside:Double?, freshCabin:Double?, remote:Bool?, target:Double) {
        // The current cabin is not a forecast for tomorrow.
        let near=abs(departure.timeIntervalSince(now))<=900
        cabin=near ? freshCabin.flatMap{(-50...85).contains($0) ? $0:nil}:nil
        remoteOn=near && remote==true
        let forecast=outside.flatMap{(-60...60).contains($0) ? $0:nil}
        if remoteOn {lead=0}
        else if let cabin,cabin>=target-2 {lead=0}
        else if let t=cabin ?? forecast {
            // A windshield may still need defrosting regardless of this comfort estimate.
            if t<=0 {lead=8}
            else if t<5 {lead=5}
            else if t<10 {lead=3}
            else {lead=0}
        } else {lead=nil}
        if let lead,lead>0 {start=departure.addingTimeInterval(-Double(60*lead))}
        else {start=nil}
    }
}

// SOC quantisation dominates a single short drive. Only retain coherent, finished
// short intervals, distinct from Journey's >=20 km calibration and any parking draw.
struct ShortTripCheck {
    struct Sample {
        let end:Date
        let km:Double
        let used:Double
    }
    private(set) var observations=[Sample]()
    private(set) var samples=[Sample]()
    private(set) var skipped=0
    let capacity:Double
    init(journey:Journey,frames:[TelemetryFrame],gap:Date?,now:Date,capacity:Double) {
        self.capacity=capacity
        guard (10...250).contains(capacity),let first=frames.first else {return}
        let recent=now.addingTimeInterval(-14*86400)
        let cutoff=max(first.at,now.addingTimeInterval(-90*86400))
        let segments=journey.intervals.prefix(while:{$0.end.at>=cutoff})
        guard !segments.isEmpty else {return}
        let points=journey.points
        let validFrames=frames.suffix(10080).filter{$0.at>=cutoff && $0.checked<=$0.at.addingTimeInterval(600) && $0.at<=$0.checked && $0.checked<=now}
        let map=Dictionary(validFrames.map{($0.at,$0)},uniquingKeysWith:{a,b in
            a.values==b.values ? a:TelemetryFrame(at:a.at,checked:a.checked,values:[])
        })
        func matched(_ p:CarReading) -> TelemetryFrame? {
            guard let f=map[p.at],f["odometer"]==p.odometer,f["chargeLevel"]==p.soc,
                  f["distanceToEmptyOnBatteryOnly"]==p.range,
                  f.chargingState(at:f.checked)?.connected==false else {return nil}
            return f
        }
        var cursor=points.count
        for segment in segments {
            let a=segment.start,b=segment.end
            guard (2...50).contains(segment.distance) else {continue}
            let watch=segment.distance<=10 && a.at>=recent
            if watch {skipped+=1}
            let elapsed=b.at.timeIntervalSince(a.at)
            guard !segment.excluded, a.at>=cutoff, b.at<=now,
                  gap.map({$0<a.at || $0>b.at}) ?? true,
                  (60...5400).contains(elapsed), segment.distance*3600<=25*elapsed,
                  (0...100).contains(a.soc),(0...100).contains(b.soc),
                  segment.drop>=0,segment.drop*capacity<=segment.distance*100,
                  let end=matched(b) else {continue}
            while cursor>0 && points[cursor-1].at>b.at {cursor-=1}
            // The P report can follow the last odometer change. Confirm the stop,
            // but never add energy spent after the last movement.
            var arrival=b.at
            if end["gearAutoStatus"] != 0 || end["speed"] != 0 {
                guard cursor<points.count else {continue}
                let next=points[cursor]
                guard next.odometer==b.odometer,next.soc<=b.soc,b.soc-next.soc<=1,
                      next.at.timeIntervalSince(b.at)<=600,let stop=matched(next),
                      stop["gearAutoStatus"]==0,stop["speed"]==0,
                      gap.map({$0<b.at || $0>next.at}) ?? true else {continue}
                arrival=next.at
            }
            var i=cursor-1, seenMotion=false
            while i>=0 && points[i].at>=a.at {
                let p=points[i]
                guard let f=matched(p),let speed=f["speed"],(0...180).contains(speed),
                      let gear=f["gearAutoStatus"],[0,1,2,3].contains(gear) else {break}
                if speed>0 {
                    guard gear==1 || gear==3 else {break}
                    seenMotion=true
                }
                if p.at==a.at {
                    if seenMotion && gear==0 && speed==0 {
                        let sample=Sample(end:arrival,km:segment.distance,used:segment.drop*capacity/100)
                        observations.append(sample)
                        if watch {samples.append(sample);skipped-=1}
                    }
                    break
                }
                guard i>0,let before=points[i-1].odometer,let after=p.odometer,
                      after>=before,after-before<=180*p.at.timeIntervalSince(points[i-1].at)/3600,
                      p.at.timeIntervalSince(points[i-1].at)<=600,points[i-1].soc>=p.soc else {break}
                i-=1
            }
        }
    }
    struct Result {
        let pointEnergy:Double
        var count=0,km=0.0,used=0.0,expected=0.0,days=0,highDays=0,matched=0
        var complete:Bool {count>=4 && km>=20 && days>=2 && expected>0}
        var observed:Double? {complete ? used*100/km:nil}
        var normal:Double? {complete ? expected*100/km:nil}
        var high:Bool {
            complete && highDays>=2 && used>expected*1.25 && used-Double(count)*pointEnergy>expected
        }
    }
    func evaluate(profile:CommuteProfile,daily:[String:Double],now:Date) -> Result {
        var total=Result(pointEnergy:capacity/100)
        var groups=[String:(Double,Double)]()
        for s in samples where (0...14*86400).contains(now.timeIntervalSince(s.end)) {
            let day=CommuteWeather.day(s.end)
            guard let ref=profile.comparisonRate(daily[day]) else {continue}
            let used=s.used,expected=ref*s.km/100
            total.km+=s.km;total.used+=used;total.expected+=expected;total.count+=1
            if profile.reference(temperature:daily[day]).band != nil {total.matched+=1}
            let before=groups[day] ?? (0,0)
            groups[day]=(before.0+used,before.1+expected)
        }
        total.days=groups.count
        total.highDays=groups.values.filter{$0.0>$0.1*1.25}.count
        return total
    }
}

// Fixed city window. No departure, trip history, location or account is in the request.
struct CommuteWeather:Sendable {
    static let zone=TimeZone(identifier:"Asia/Shanghai")!
    static let calendar:Calendar = {
        var cal=Calendar(identifier:.gregorian);cal.timeZone=zone
        return cal
    }()
    static func day(_ date:Date) -> String {
        let c=calendar.dateComponents([.year,.month,.day],from:date)
        return String(format:"%04d-%02d-%02d",c.year!,c.month!,c.day!)
    }
    let measured:Date
    let current:Double
    let daily:[String:Double]
    let hourly:[String:Double]
    func usable(_ now:Date)->Bool {
        (0...5400).contains(now.timeIntervalSince(measured)) && Self.day(now)==Self.day(measured)
    }
    func outside(at departure:Date,now:Date) -> Double? {
        guard usable(now) else {return nil}
        if abs(now.timeIntervalSince(departure))<900 {return current}
        let h=Self.calendar.component(.hour,from:departure)
        return hourly[Self.day(departure)+String(format:"T%02d:00",h)]
    }
    static func decode(_ data:Data,now:Date)->Self? {
        struct Response:Decodable {
            struct Current:Decodable {let time:String;let temperature_2m:Double}
            struct Daily:Decodable {let time:[String];let temperature_2m_mean:[Double?]}
            struct Hourly:Decodable {let time:[String];let temperature_2m:[Double?]}
            let current:Current
            let daily:Daily
            let hourly:Hourly
            let current_units,daily_units,hourly_units:[String:String]
            let utc_offset_seconds:Int
            let timezone:String
        }
        let fmt=DateFormatter()
        fmt.locale=Locale(identifier:"en_US_POSIX");fmt.timeZone=zone;fmt.dateFormat="yyyy-MM-dd'T'HH:mm"
        guard data.count<65536,let r=try? JSONDecoder().decode(Response.self,from:data),
              r.timezone=="Asia/Shanghai",r.utc_offset_seconds==28800,
              r.current_units["temperature_2m"]=="°C",r.hourly_units["temperature_2m"]=="°C",
              r.daily_units["temperature_2m_mean"]=="°C",
              let at=fmt.date(from:r.current.time),fmt.string(from:at)==r.current.time,
              (-60...60).contains(r.current.temperature_2m),r.daily.time.count==16,
              r.daily.temperature_2m_mean.count==16,r.hourly.time.count==384,r.hourly.temperature_2m.count==384 else {return nil}
        var means=[String:Double](),hours=[String:Double]()
        for i in 0..<16 {
            let date=day(now.addingTimeInterval(Double(i-14)*86400))
            guard r.daily.time[i]==date else {return nil}
            if let value=r.daily.temperature_2m_mean[i],(-60...60).contains(value) {means[date]=value}
            for j in 0..<24 {
                let t=date+String(format:"T%02d:00",j),index=i*24+j
                guard r.hourly.time[index]==t else {return nil}
                if let value=r.hourly.temperature_2m[index],(-60...60).contains(value){hours[t]=value}
            }
        }
        let item=Self(measured:at,current:r.current.temperature_2m,daily:means,hourly:hours)
        return item.usable(now) ? item:nil
    }
    #if os(iOS)
    @MainActor static func fetch(city:String) async -> Self? {
        guard let (_,lat,lon)=DuoWeather.cities.first(where:{$0.0==city}),
              let url=URL(string:"https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&hourly=temperature_2m&daily=temperature_2m_mean&current=temperature_2m&timezone=Asia%2FShanghai&past_days=14&forecast_days=2")
        else {return nil}
        let config=URLSessionConfiguration.ephemeral
        config.httpCookieStorage=nil;config.urlCredentialStorage=nil;config.urlCache=nil
        config.timeoutIntervalForResource=10
        let session=URLSession(configuration:config,delegate:WeatherTransport(),delegateQueue:nil)
        defer {session.invalidateAndCancel()}
        guard let (data,reply)=try? await session.data(from:url),!Task.isCancelled,
              let http=reply as? HTTPURLResponse,http.statusCode==200,http.url==url else {return nil}
        return decode(data,now:Date())
    }
    #endif
}
