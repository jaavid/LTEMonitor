import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor struct LinkOverview: View {
    @ObservedObject var model: LinkMonitor
    @State private var hours = 1.0
    @State private var exportMessage = ""
    var body: some View {
        let end = Date()
        let start = end.addingTimeInterval(-hours*3600)
        let range = start...end
        let current = model.records.filter { $0.identity == model.identity && $0.transport == model.transport && range.contains($0.date) }
        let traffic = current.filter { !$0.isProbe }.map(\.chartSample)
        let probes = current.filter(\.isProbe)
        let latency = probes.map(\.chartSample)
        let loss = probes.map(\.lossSample)
        let latest = current.last { !$0.isProbe }
        let lastProbe = probes.last
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Text("LinkWatch").font(.title2.bold())
                        Label(model.available ? "Network path available" : "No available path",systemImage:model.available ? "checkmark.circle" : "wifi.slash")
                            .font(.caption).foregroundStyle(model.available ? Color.green : Color.secondary)
                    }
                    Spacer()
                    Toggle("Check every minute",isOn:$model.automaticChecks).toggleStyle(.switch).controlSize(.small)
                    Button("Check now") { Task { await model.check() } }.disabled(!model.available || model.checking)
                    if model.checking { ProgressView().controlSize(.small) }
                    Button("Export CSV…") { export() }.disabled(model.records.isEmpty)
                }
                HStack(spacing:18) {
                    info("Network",model.identity.ssid ?? model.transport)
                    info("Interface",model.identity.interface)
                    info("Local IP",model.identity.address)
                    info("Gateway",model.identity.gateway)
                    Spacer(minLength:0)
                }
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:8),count:4),spacing:8) {
                    tile("Download",latest?.down,unit:"Mbps")
                    tile("Upload",latest?.up,unit:"Mbps")
                    tile("Wi-Fi RSSI",latest?.wifiRSSI,unit:"dBm")
                    tile("Internet RTT",lastProbe?.internetRTT,unit:"ms")
                }
                HStack {
                    Text("Current network · history").font(.headline)
                    Spacer()
                    Picker("Range",selection:$hours) {
                        Text("15m").tag(0.25); Text("1h").tag(1.0); Text("6h").tag(6.0); Text("24h").tag(24.0); Text("7d").tag(168.0)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:245)
                }
                LazyVGrid(columns:[GridItem(.flexible(),spacing:12),GridItem(.flexible(),spacing:12)],spacing:12) {
                    ChartCard(title:"Mac interface traffic",unit:"Mbps",series:[.init(name:"Download",color:.blue,key:\.down),.init(name:"Upload",color:.orange,key:\.up)],samples:traffic,domain:range,maxGap:30,zeroBaseline:true)
                    ChartCard(title:"Wi-Fi signal",unit:"dBm",series:[.init(name:"RSSI",color:.teal,key:\.rssi)],samples:traffic,domain:range,maxGap:30)
                    ChartCard(title:"Public IP latency",unit:"ms",series:[.init(name:"1.1.1.1",color:.blue,key:\.latency)],samples:latency,domain:range,maxGap:120,zeroBaseline:true)
                    ChartCard(title:"Packet loss",unit:"%",series:[.init(name:"Internet",color:.orange,key:\.down),.init(name:"Gateway",color:.purple,key:\.up)],samples:loss,domain:range,maxGap:120,zeroBaseline:true)
                }
                HStack {
                    Text("DNS: " + (lastProbe?.dnsOK.map { $0 ? "Resolved" : "Failed" } ?? "Not measured"))
                    if let ms = lastProbe?.dnsMS { Text(String(format:"%.0f ms",ms)) }
                    Spacer()
                    if let lastProbe { Text("Last check: " + lastProbe.date.formatted(date:.omitted,time:.standard)) }
                }.font(.caption).foregroundStyle(.secondary)
                Text("Passive stats every 10 seconds. Optional active checks send three ICMP packets per IPv4 target and one DNS query per minute. Interface traffic is the Mac's traffic, not a speed test. A Wi-Fi hotspot appears as Wi-Fi; cellular signal belongs to the phone and is not available here. SSID may be hidden by macOS permissions.")
                    .font(.caption).foregroundStyle(.secondary)
                if model.historyWarning { Text("Network history could not be saved.").font(.caption).foregroundStyle(.orange) }
                if !exportMessage.isEmpty { Text(exportMessage).font(.caption).foregroundStyle(.secondary) }
                Text("Recent network sessions").font(.headline)
                let passive = model.records.filter { !$0.isProbe }
                let changes = passive.enumerated().filter { i,r in
                    i == 0 || passive[i-1].identity != r.identity || passive[i-1].available != r.available || passive[i-1].transport != r.transport
                }.map(\.element)
                ForEach(Array(changes.suffix(12).reversed())) { r in
                    HStack {
                        Image(systemName:r.available ? "network" : "wifi.slash").foregroundStyle(.secondary)
                        Text(r.available ? (r.identity.ssid ?? r.transport) : "Path unavailable")
                        Text(r.identity.gateway ?? "—").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text(r.date.formatted(date:.abbreviated,time:.shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.padding(16)
        }
    }
    private func info(_ title:String,_ value:String?) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value ?? "—").font(.callout.weight(.medium)).lineLimit(1).textSelection(.enabled)
        }
    }
    private func tile(_ title:String,_ value:Double?,unit:String) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.map { String(format:"%.1f %@",$0,unit) } ?? "—").font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(10).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
    }
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "LinkWatch-network-history.csv"
        panel.message = "Includes local network names, IP addresses and telemetry. No credentials."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try LinkHistory.csv(model.records).write(to:url,atomically:true,encoding:.utf8); exportMessage = "Exported \(model.records.count) records." }
        catch { exportMessage = "Export failed: " + error.localizedDescription }
    }
}
