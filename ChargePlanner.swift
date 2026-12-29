import SwiftUI

@MainActor struct ChargePlanner: View {
    let plan: StationPlan
    let energy: StationEnergy?
    let history: ChargeHistory
    let pick: (NearbyStation) -> Void
    let check: (NearbyStation) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("trip.km") private var km = 0.0
    @AppStorage("trip.round") private var round = false
    @State private var goal = 80

    private let surface = Color(uiColor: .secondarySystemGroupedBackground)
    private let green = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ?
        UIColor(red: 0.39, green: 0.91, blue: 0.77, alpha: 1) : UIColor(red: 0, green: 0.43, blue: 0.34, alpha: 1) })
    private var trip: RouteEstimate {
        RouteEstimate(km: km, round: round, soc: energy?.soc, rate: energy?.kmPerPercent, reserve: energy?.reserve ?? 0)
    }
    private var target: Double { goal == 0 ? trip.goal ?? 80 : Double(goal) }
    private func number(_ n: Double) -> String { n.formatted(.number.precision(.fractionLength(0...1))) }
    private func money(_ amount: Double) -> String { "¥" + amount.formatted(.number.precision(.fractionLength(2))) }

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text("补能试算").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成") { dismiss() }
                    .font(.body.weight(.medium)).padding(.horizontal, 17).frame(minHeight: 44)
                    .duoCapsule().accessibilityIdentifier("charge.done")
            }.padding(.top, 10)
            GeometryReader { geo in
                if let station = plan.selected {
                    let rows = plan.chargingOptions(energy: energy, target: target, history: history)
                    let selected = rows.first { $0.station == station }
                    let wide = geo.size.width >= 575 && !type.isAccessibilitySize
                    if wide, let split = splitHeight(geo), let energy, let quote = selected?.estimate {
                        desk(station, quote, energy, rows, split)
                    } else if wide {
                        HStack(alignment: .top, spacing: 12) {
                            ScrollView { summary(station, selected?.estimate) }.frame(maxWidth: .infinity)
                            ScrollView { comparison(rows) }.frame(maxWidth: .infinity)
                        }
                    } else {
                        ScrollViewReader { scroll in
                            ScrollView {
                                VStack(spacing: 14) {
                                    summary(station, selected?.estimate).id("charge.top")
                                    comparison(rows)
                                }
                            }.onChange(of: station.id) { _,_ in scroll.scrollTo("charge.top", anchor: .top) }
                        }
                    }
                }
            }
        }.padding(.horizontal, 15)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .privacySensitive()
    }

    private func splitHeight(_ geo: GeometryProxy) -> CGFloat? {
        if case .desk(let middle) = DuoLayout.inView(geo) { return middle }
        return geo.size.height > 1.1 * geo.size.width ? geo.size.height * 0.46 : nil
    }

    private func desk(_ station: NearbyStation, _ quote: ChargeEstimate, _ energy: StationEnergy,
                      _ rows: [StationPlan.ChargeOption], _ split: CGFloat) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        site(station)
                        forecast(quote, energy)
                    }.frame(minHeight: max(130, split - 20))
                }.frame(maxWidth: .infinity)
                ScrollView {
                    Group {
                        if quote.netKWh > 0 { references(quote) }
                        else { limits }
                    }.frame(minHeight: max(130, split - 20))
                }.frame(maxWidth: .infinity)
            }.frame(height: max(130, split - 9))
            Divider()
            HStack(alignment: .top, spacing: 12) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        picker(energy)
                        waitHint(rows)
                        lookup(station)
                        if quote.netKWh > 0 { limits }
                    }.padding(.top, 8)
                }.frame(maxWidth: .infinity)
                ScrollView {
                    if rows.count > 1 { comparison(rows, separated: true) }
                    else { Text("暂无其他已算路线的站点").foregroundStyle(.secondary).padding(.top, 8) }
                }.frame(maxWidth: .infinity)
            }
        }
    }

    private func site(_ station: NearbyStation) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(station.listName).font(.headline).accessibilityIdentifier("charge.station")
            if !station.address.isEmpty { Text(station.address).font(.footnote).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lookup(_ station: NearbyStation) -> some View {
        Button { check(station) } label: {
            Label("高德查本站", systemImage: "magnifyingglass").frame(minHeight: 44)
        }.font(.subheadline.weight(.medium)).accessibilityIdentifier("charge.lookup")
    }

    private func picker(_ energy: StationEnergy) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("目标电量 · 仅供试算").font(.subheadline.weight(.semibold))
            Picker("目标电量", selection: $goal) {
                ForEach([80,90,100], id: \.self) { n in Text("\(n)%").tag(n) }
                if trip.goal != nil { Text("按出行").tag(0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("charge.target")
            if goal == 0 {
                Text("从本站再走 \(number(trip.distance)) km，预留 \(number(energy.reserve))%。")
                    .font(.footnote).foregroundStyle(.secondary)
                if trip.enRoute > 0 {
                    Text("充到 100% 仍需途中再补电。").font(.footnote.bold()).foregroundStyle(.orange)
                }
            }
        }
    }

    @ViewBuilder private func waitHint(_ rows: [StationPlan.ChargeOption]) -> some View {
        if let energy, let gap = plan.waitDifference(rows, reserve: energy.reserve) {
            VStack(alignment: .leading, spacing: 5) {
                Label("\(gap.first) 号比 \(gap.second) 号约快 \(gap.minutes) 分钟", systemImage: "timer")
                    .font(.subheadline.bold()).foregroundStyle(green)
                Text("若 \(gap.first) 号多排 \(gap.minutes) 分钟，两站用时就差不多。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(green.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
                .accessibilityIdentifier("charge.gap")
        }
    }

    private var limits: some View {
        Text("仅比较已算路线，不含等位。充电类型按站名推断，用时至少需要两段同类型记录覆盖该电量区间。按所设电池容量估算，未计损耗和额外费用。余枪和实时价格请向运营商核实。")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func summary(_ station: NearbyStation, _ quote: ChargeEstimate?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                site(station)
                lookup(station)
            }
            if let energy {
                picker(energy)
                if let quote {
                    forecast(quote, energy)
                    if quote.netKWh > 0 { references(quote) }
                } else if plan.current != nil {
                    Label("按当前电量预计无法抵达，请另选更近的站。", systemImage: "exclamationmark.triangle")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                } else {
                    Text("等待本站驾车路线，暂不按直线距离估算。").font(.subheadline)
                }
            } else {
                Text("还没有可匹配的车位、电量和个人续航数据。可先核实站点，暂不估算费用和时长。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func forecast(_ quote: ChargeEstimate, _ energy: StationEnergy) -> some View {
        let low = quote.arrival < energy.reserve
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("到站约 " + StationMath.percent(quote.arrival, reserve: energy.reserve))
                    .foregroundStyle(low ? Color.orange : Color.secondary)
                Spacer()
                Text("目标 \(number(target))%").foregroundStyle(green)
            }.font(.subheadline.weight(.semibold))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(green).frame(width: g.size.width * max(target, quote.arrival) / 100)
                    Capsule().fill(.blue).frame(width: g.size.width * quote.arrival / 100)
                }
            }.frame(height: 8).accessibilityHidden(true)
            if max(target, quote.arrival) < energy.reserve {
                Text("目标仍低于预留，请调整目标。").font(.footnote.bold()).foregroundStyle(.orange)
            } else if low || energy.parked {
                Text([low ? "到站低于预留" : nil, energy.parked ? "驻车参考" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote.weight(.medium)).foregroundStyle(.orange)
            }
            if quote.netKWh > 0 {
                Text("预计净补 \(quote.netKWh < 0.1 ? "不足 0.1" : number(quote.netKWh)) kWh").font(.system(.title2, design: .rounded, weight: .bold))
                    .accessibilityIdentifier("charge.need")
            } else {
                Text("到站已达目标，无需补电").font(.headline).foregroundStyle(green)
                    .accessibilityIdentifier("charge.enough")
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("预留 \(number(energy.reserve))% 后可开 \(number(quote.usableKM.rounded(.down))) km")
                    .foregroundStyle(.secondary)
                if quote.addedKM >= 1 {
                    Text("+\(number(quote.addedKM.rounded(.down))) km").fontWeight(.semibold).foregroundStyle(green)
                        .accessibilityLabel("相较到站时增加 \(number(quote.addedKM.rounded(.down))) 公里")
                }
            }.font(.footnote)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(surface, in: RoundedRectangle(cornerRadius: 22)).monospacedDigit()
    }

    private func references(_ quote: ChargeEstimate) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if let time = quote.duration, let total = quote.totalMinutes {
                Label("驾车加充电约 \(total) 分钟", systemImage: "clock")
                    .font(.headline).accessibilityIdentifier("charge.duration")
                Text("驾车 \(quote.driveMinutes) 分钟，充电约 \(time.minutes) 分钟。参考近 30 天 \(time.count) 段\(quote.direct == true ? "直流" : "交流")记录的中位数，未计排队。")
            } else {
                Label("若留 30 分钟充电", systemImage: "clock").font(.headline)
                Text("平均净功率需约 \(number(quote.netKWh * 2)) kW。"
                     + (quote.direct == nil ? "站点充电类型待核实。" : "相同电量区间的充电记录不足。"))
            }
            Divider().padding(.vertical, 3)
            if let price = history.price, let cost = quote.cost {
                Label("按历史均价约 " + money(cost), systemImage: "wallet.pass")
                    .font(.headline).accessibilityIdentifier("charge.cost")
                Text("近 90 天 \(price.count) 笔公充实付，平均 \(money(price.perKWh))/度。本站现价待核实。")
            } else {
                Label("电价差多少", systemImage: "wallet.pass").font(.headline)
                Text("每度相差 0.10 元，这次约差 \(money(quote.netKWh * 0.1))。暂无近期公充实付记录。")
            }
        }.font(.footnote).padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(surface, in: RoundedRectangle(cornerRadius: 22)).monospacedDigit()
    }

    private func comparison(_ rows: [StationPlan.ChargeOption], separated: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if rows.count > 1 {
                let combined = rows.allSatisfy { $0.estimate?.totalMinutes != nil } && rows.contains { ($0.estimate?.netKWh ?? 0) > 0 }
                Text(combined ? "按驾车加充电时间" : "按驾车时间")
                    .font(.headline).accessibilityIdentifier("charge.order")
                if !separated { waitHint(rows) }
                VStack(spacing: 0) {
                    ForEach(rows, id: \.station.id) { row in
                        let station = row.station
                        let chosen = station == plan.selected
                        if rows.first?.station != station { Divider().padding(.leading, 14) }
                        Button { pick(station) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .center, spacing: 6) {
                                    Text("\(row.index + 1)").font(.system(.caption, design: .rounded).bold())
                                        .foregroundStyle(chosen ? .white : green)
                                        .frame(width: 24, height: 24)
                                        .background(chosen ? Color(red: 0, green: 0.43, blue: 0.34) : green.opacity(0.10), in: Circle())
                                    Text(station.listName).font(.subheadline.weight(.semibold)).lineLimit(2)
                                    Spacer(minLength: 0)
                                    if chosen { Image(systemName: "checkmark").foregroundStyle(green).font(.caption.bold()) }
                                }
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(row.caption(reserve: energy?.reserve))
                                        .font(.footnote).foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                    if let total = row.estimate?.totalMinutes, combined {
                                        Text("约 \(total) 分钟").font(.subheadline.bold()).monospacedDigit()
                                            .fixedSize(horizontal: true, vertical: false)
                                    }
                                }
                            }.padding(13).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle()).background(chosen ? green.opacity(0.08) : Color.clear)
                        }.buttonStyle(.plain).accessibilityIdentifier("charge.option.\(row.index)")
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }.background(surface).clipShape(RoundedRectangle(cornerRadius: 20))
            }
            if !separated { limits }
        }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
    }
}
