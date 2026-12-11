import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor struct DiagnosticsView: View {
    @ObservedObject var model: Monitor
    @State private var report: DiagnosticReport?
    @State private var testing = false
    @State private var exportMessage = ""
    var body: some View {
        let events = NetworkHistory.events(model.samples)
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Text("Modem diagnostics").font(.title2.bold())
                        Text("Check the local link, public IP and DNS independently.").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if testing { ProgressView().controlSize(.small) }
                    Button("Run checks") { runChecks() }.disabled(testing || !model.running)
                    Button("Export CSV…") { export() }.disabled(model.samples.isEmpty)
                }
                Text("Checks are on demand: 3 ICMP packets per IPv4 target and one DNS query for example.com via dig. No speed test or continuous external traffic.")
                    .font(.caption).foregroundStyle(.secondary)
                if let report {
                    HStack(alignment:.top,spacing:10) {
                        pingCard("Router",report.routerHost ?? "Unknown",report.router)
                        pingCard("Public IP","1.1.1.1",report.internet)
                        GroupBox("DNS") {
                            VStack(alignment:.leading,spacing:6) {
                                Text("example.com").font(.caption).foregroundStyle(.secondary)
                                Text(report.dns.map { $0.resolved ? "Resolved" : $0.status } ?? "No result").font(.headline)
                                Text(report.dns?.milliseconds.map { String(format:"%.0f ms",$0) } ?? "—").monospacedDigit()
                                Text("dig query").font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }.frame(maxWidth:.infinity)
                    }
                    Text(report.assessment).font(.callout)
                    Text("Checked " + report.date.formatted(date:.abbreviated,time:.standard) + " · RTT deviation is a variability indicator, not a standardized jitter test.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Run checks to inspect the current network.").foregroundStyle(.secondary)
                }
                Divider()
                HStack {
                    Text("Event timeline").font(.headline)
                    Spacer()
                    Text("Last 7 days · newest first").font(.caption).foregroundStyle(.secondary)
                }
                if events.isEmpty {
                    Text("No recorded transitions yet. Older history lacks connection metadata; new samples populate the timeline.")
                        .font(.callout).foregroundStyle(.secondary).padding(.vertical,8)
                } else {
                    LazyVStack(alignment:.leading,spacing:8) {
                        ForEach(Array(events.suffix(100).reversed())) { event in
                            HStack(alignment:.top,spacing:10) {
                                Image(systemName:event.warning ? "exclamationmark.triangle" : "arrow.left.arrow.right")
                                    .foregroundStyle(event.warning ? Color.orange : Color.secondary)
                                    .frame(width:18)
                                VStack(alignment:.leading,spacing:3) {
                                    Text(event.title).font(.callout.weight(.medium))
                                    Text(event.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(event.date.formatted(date:.abbreviated,time:.standard)).font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical,4)
                            Divider()
                        }
                    }
                }
                if !exportMessage.isEmpty { Text(exportMessage).font(.caption).foregroundStyle(.secondary) }
                Text("The CSV is saved locally and includes cell IDs and band information, but never credentials.").font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }
    }
    private func pingCard(_ title:String,_ target:String,_ result:PingResult?) -> some View {
        GroupBox(title) {
            VStack(alignment:.leading,spacing:6) {
                Text(target).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text(result?.average.map { String(format:"%.1f ms",$0) } ?? "—").font(.headline).monospacedDigit()
                Text(result.map { String(format:"%.1f%% loss (%d/%d)",$0.loss,$0.received,$0.sent) } ?? "No usable ping result")
                    .font(.caption)
                Text(result?.deviation.map { String(format:"RTT stddev %.1f ms",$0) } ?? "RTT stddev —").font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.frame(maxWidth:.infinity)
    }
    private func runChecks() {
        let address = model.address
        testing = true
        Task {
            let value = await Task.detached(priority:.utility) { DiagnosticReport.collect(routerURL:address) }.value
            report = value
            testing = false
        }
    }
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "LinkWatch-modem-history.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try NetworkHistory.csv(model.samples).write(to:url,atomically:true,encoding:.utf8)
            exportMessage = "Exported \(model.samples.count) samples."
        } catch { exportMessage = "Export failed: " + error.localizedDescription }
    }
}
