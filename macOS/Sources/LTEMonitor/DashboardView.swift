import SwiftUI
import Charts

private struct MetricSeries: Identifiable {
    let name: String
    let color: Color
    let key: KeyPath<Sample,Double?>
    var id: String { name }
}

@MainActor struct DashboardView: View {
    @ObservedObject var model: Monitor
    @Binding var hours: Double
    private let columns = [GridItem(.flexible(),spacing:12),GridItem(.flexible(),spacing:12)]
    var body: some View {
        let end = Date()
        let start = end.addingTimeInterval(-hours*3600)
        let samples = model.samples.filter { $0.date >= start && $0.date <= end }
        let maxGap = max(60,model.interval*3)
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack(alignment:.center) {
                    VStack(alignment:.leading,spacing:3) {
                        Text("LTE Monitor").font(.title2.bold())
                        Label(model.message,systemImage:model.running ? "antenna.radiowaves.left.and.right" : "pause.circle")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Button(model.running ? "Stop" : "Connect") {
                        if model.running { model.stop() } else { model.start() }
                    }.disabled(model.busy)
                    Button { Task { await model.poll() } } label: { Image(systemName:"arrow.clockwise") }
                        .help("Refresh now").disabled(!model.running || model.busy)
                    Picker("Range",selection:$hours) {
                        Text("15m").tag(0.25); Text("1h").tag(1.0); Text("6h").tag(6.0); Text("24h").tag(24.0); Text("7d").tag(168.0)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:245)
                }
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:4),spacing:8) {
                    metric("RSRP",model.signal["rsrp"]); metric("RSRQ",model.signal["rsrq"])
                    metric("SINR",model.signal["sinr"]); metric("RSSI",model.signal["rssi"])
                }
                HStack(spacing:18) {
                    detail("Band",model.signal["band"]); detail("Cell ID",model.signal["cell_id"])
                    detail("PCI",model.signal["pci"])
                    detail("Link",model.status["ConnectionStatus"] == "901" ? "Connected" : model.status["ConnectionStatus"])
                    Spacer()
                    if let last = model.samples.last {
                        Text("Updated " + last.date.formatted(date:.omitted,time:.standard)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                LazyVGrid(columns:columns,spacing:12) {
                    ChartCard(title:"Signal strength",unit:"dBm",series:[.init(name:"RSRP",color:.blue,key:\.rsrp),.init(name:"RSSI",color:.orange,key:\.rssi)],samples:samples,domain:start...end,maxGap:maxGap)
                    ChartCard(title:"Signal quality",unit:"dB",series:[.init(name:"SINR",color:.green,key:\.sinr),.init(name:"RSRQ",color:.purple,key:\.rsrq)],samples:samples,domain:start...end,maxGap:maxGap)
                    ChartCard(title:"Traffic",unit:"Mbps",series:[.init(name:"Download",color:.blue,key:\.down),.init(name:"Upload",color:.orange,key:\.up)],samples:samples,domain:start...end,maxGap:maxGap,zeroBaseline:true)
                    ChartCard(title:"Router API latency",unit:"ms",series:[.init(name:"Response",color:.teal,key:\.latency)],samples:samples,domain:start...end,maxGap:maxGap,zeroBaseline:true)
                }
                Text("Hover over a chart to inspect values. Gaps indicate missing samples. API latency measures the modem, not internet ping. History: 7 days while running.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }
    }
    private func metric(_ label:String,_ value:String?) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—").font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
            .background(.quaternary,in:RoundedRectangle(cornerRadius:8))
    }
    private func detail(_ name:String,_ value:String?) -> some View {
        HStack(spacing:4) {
            Text(name).foregroundStyle(.secondary)
            Text(value ?? "—").fontWeight(.medium).monospacedDigit().lineLimit(1)
        }.font(.caption)
    }
}

private struct ChartCard: View {
    let title: String
    let unit: String
    let series: [MetricSeries]
    let samples: [Sample]
    let domain: ClosedRange<Date>
    let maxGap: TimeInterval
    var zeroBaseline = false
    @State private var hoverDate: Date?
    private var displayed: Sample? {
        guard let hoverDate else { return samples.last }
        guard let sample = ChartHistory.nearest(samples,to:hoverDate), abs(sample.date.timeIntervalSince(hoverDate)) <= maxGap else { return nil }
        return sample
    }
    var body: some View {
        let data = series.map { metric in ChartHistory.points(samples,key:metric.key,maxGap:maxGap) }
        let allValues = data.flatMap { $0.map(\.value) }
        let minimum = allValues.min() ?? 0
        let maximum = allValues.max() ?? 1
        let padding = max((maximum-minimum)*0.12,unit == "Mbps" ? 0.1 : 1)
        let lower = zeroBaseline ? 0 : minimum-padding
        let upper = max(lower+padding,maximum+padding)
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Text(unit).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let hoverDate { Text(hoverDate.formatted(date:.omitted,time:.standard)).font(.caption2).foregroundStyle(.secondary) }
            }
            HStack(spacing:12) {
                ForEach(series) { metric in
                    HStack(spacing:4) {
                        Circle().fill(metric.color).frame(width:7,height:7)
                        Text(metric.name).font(.caption).foregroundStyle(.secondary)
                        Text(formatted(displayed?[keyPath:metric.key])).font(.caption.weight(.semibold).monospacedDigit())
                    }
                }
                Spacer(minLength:0)
            }
            if allValues.isEmpty {
                VStack(spacing:5) {
                    Image(systemName:"chart.xyaxis.line").font(.title3)
                    Text("No data in this range").font(.caption)
                }.foregroundStyle(.secondary).frame(maxWidth:.infinity).frame(height:123)
            } else {
                Chart {
                    ForEach(Array(series.indices),id:\.self) { i in
                        ForEach(data[i]) { point in
                            if point.isolated {
                                PointMark(x:.value("Time",point.date),y:.value(unit,point.value))
                                    .foregroundStyle(series[i].color).symbolSize(16)
                            } else {
                                LineMark(x:.value("Time",point.date),y:.value(unit,point.value),series:.value("Segment","\(i)-\(point.segment)"))
                                    .foregroundStyle(series[i].color).lineStyle(StrokeStyle(lineWidth:1.6,lineCap:.round,lineJoin:.round))
                            }
                        }
                    }
                    if let hoverDate {
                        RuleMark(x:.value("Cursor",hoverDate)).foregroundStyle(.secondary.opacity(0.55)).lineStyle(StrokeStyle(lineWidth:1,dash:[3,3]))
                    }
                }
                .chartXScale(domain:domain)
                .chartYScale(domain:lower...upper)
                .chartLegend(.hidden)
                .chartYAxis { AxisMarks(position:.leading,values:.automatic(desiredCount:3)) }
                .chartXAxis { AxisMarks(values:.automatic(desiredCount:4)) }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    let frame = geo[proxy.plotAreaFrame]
                                    if frame.contains(location) {
                                        hoverDate = proxy.value(atX:location.x-frame.minX,as:Date.self)
                                    } else { hoverDate = nil }
                                case .ended: hoverDate = nil
                                }
                            }
                    }
                }
                .frame(height:123)
            }
        }.padding(12)
            .frame(maxWidth:.infinity,alignment:.leading)
            .background(.background,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(.quaternary,lineWidth:1))
    }
    private func formatted(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(unit == "Mbps" ? 2 : 1)))
    }
}
