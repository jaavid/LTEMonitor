import SwiftUI
import Charts

@MainActor final class Monitor: ObservableObject {
    @Published var address: String
    @Published var user: String
    @Published var password: String
    @Published var running = false
    @Published var busy = false
    @Published var message = "Ready"
    @Published var samples: [Sample] = []
    @Published var signal: [String:String] = [:]
    @Published var status: [String:String] = [:]
    @Published var primary = ""
    @Published var secondary = ""
    @Published var dnsLoaded = false
    @Published var dnsMode = ""
    @Published var interval = 10.0
    @Published var remember = true
    private var router: HuaweiRouter?
    private var activeAddress = ""
    private var lastPrune = Date.distantPast
    private var failures = 0
    var nextInterval: Double { failures == 0 ? interval : min(60, interval * Double(min(failures + 1, 6))) }
    init() {
        let env = LocalStore.env()
        let initialAddress = env["ROUTER_URL"] ?? UserDefaults.standard.string(forKey:"routerURL") ?? "http://192.168.8.1"
        let initialUser = env["ROUTER_USER"] ?? UserDefaults.standard.string(forKey:"routerUser") ?? "admin"
        address = initialAddress; user = initialUser
        password = env["ROUTER_PASS"] ?? LocalStore.password(address:initialAddress,user:initialUser)
    }
    func start() {
        do {
            router = try HuaweiRouter(address: address, user: user, password: password)
            if remember && !password.isEmpty { try LocalStore.savePassword(password,address:address,user:user) }
            UserDefaults.standard.set(address,forKey:"routerURL"); UserDefaults.standard.set(user,forKey:"routerUser")
            activeAddress = address; samples = LocalStore.load(address)
            signal = [:]; status = [:]; dnsLoaded = false; failures = 0; lastPrune = .distantPast
            message = "Connecting…"; running = true
        } catch { message = error.localizedDescription }
    }
    func stop() { running = false; router = nil; dnsLoaded = false; message = "Stopped" }
    func poll() async {
        guard running, !busy, let router else { return }
        busy = true; defer { busy = false }
        do {
            let begin = Date()
            let current = try await router.get("api/monitoring/status")
            let latency = Date().timeIntervalSince(begin) * 1000
            let sig = try? await router.get("api/device/signal")
            let traffic = try? await router.get("api/monitoring/traffic-statistics")
            status = current; signal = sig ?? [:]
            let point = Sample(date:Date(),rsrp:Sample.number(sig?["rsrp"]),rsrq:Sample.number(sig?["rsrq"]),rssi:Sample.number(sig?["rssi"]),sinr:Sample.number(sig?["sinr"]),down:Sample.number(traffic?["CurrentDownloadRate"]).map{$0 * 8 / 1_000_000},up:Sample.number(traffic?["CurrentUploadRate"]).map{$0 * 8 / 1_000_000},latency:latency,routerAPI:true,connection:current["ConnectionStatus"],cellID:sig?["cell_id"],band:sig?["band"])
            failures = 0; message = sig == nil || traffic == nil ? "Connected · Some metrics unavailable" : "Connected"
            record(point,persist:persistHistory)
        } catch {
            failures += 1; signal = [:]; status = [:]; dnsLoaded = false
            message = "Unavailable: " + error.localizedDescription
            let point = Sample(date:Date(),rsrp:nil,rsrq:nil,rssi:nil,sinr:nil,down:nil,up:nil,latency:nil,routerAPI:false)
            record(point,persist:persistHistory)
            if let routerError = error as? RouterError, case .authentication = routerError { running = false; self.router = nil; message += " · Monitoring paused; check credentials" }
        }
    }
    func record(_ point: Sample, persist: (Sample) throws -> Void) {
        samples.append(point)
        do { try persist(point) } catch { message += " · History write failed" }
    }
    private func persistHistory(_ point: Sample) throws {
        if Date().timeIntervalSince(lastPrune) > 3600 {
            samples = samples.filter { $0.date > Date().addingTimeInterval(-7*86400) }
            try LocalStore.prune(activeAddress,samples:samples); lastPrune = Date()
        } else { try LocalStore.append(point,address:activeAddress) }
    }
    func readDNS() async {
        guard let router, !busy else { return }
        busy = true; defer { busy = false }
        do {
            let values = try await router.dns()
            primary = values["PrimaryDns"] ?? ""; secondary = values["SecondaryDns"] ?? ""
            dnsMode = values["DnsStatus"] ?? "Unknown"
            _ = try RouterCodec.dnsPayload(existing:values,primary:"1.1.1.1",secondary:"1.0.0.1")
            dnsLoaded = true; message = "DHCP DNS settings loaded"
        } catch { dnsLoaded = false; message = error.localizedDescription }
    }
    func saveDNS() async {
        guard let router, !busy, dnsLoaded else { return }
        busy = true; defer { busy = false }
        do { try await router.setDNS(primary:primary,secondary:secondary); message = "DHCP DNS saved and verified" }
        catch { message = "DNS not verified: " + error.localizedDescription; dnsLoaded = false }
    }
    func reboot() async {
        guard let router, !busy else { return }
        busy = true; defer { busy = false }
        do { try await router.reboot(); message = "Reboot accepted. Reconnect after the router returns." }
        catch { message = "Reboot result unknown or rejected: " + error.localizedDescription }
        running = false; self.router = nil; dnsLoaded = false; signal = [:]; status = [:]
    }
}
@MainActor struct MonitorView: View {
    @StateObject private var model = Monitor()
    @State private var hours = 1.0
    @State private var confirmReboot = false
    @State private var confirmDNS = false
    var body: some View {
        TabView {
            DashboardView(model:model,hours:$hours)
                .tabItem { Label("Overview",systemImage:"chart.xyaxis.line") }
            DiagnosticsView(model:model)
                .tabItem { Label("Diagnostics",systemImage:"waveform.path.ecg") }
            Form {
                Section("Router connection") {
                    TextField("Router URL",text:$model.address).disabled(model.running || model.busy)
                    TextField("Username",text:$model.user).disabled(model.running || model.busy)
                    SecureField("Password",text:$model.password).disabled(model.running || model.busy)
                    Toggle("Remember password in Keychain",isOn:$model.remember).disabled(model.running || model.busy)
                    Stepper("Polling every \(Int(model.interval)) seconds",value:$model.interval,in:5...60,step:5)
                    Button(model.running ? "Disconnect" : "Connect") { if model.running { model.stop() } else { model.start() } }.disabled(model.busy)
                }
                Section("DHCP DNS — LAN clients") {
                    Button("Read DNS from modem") { Task { await model.readDNS() } }.disabled(!model.running || model.busy)
                    TextField("Primary IPv4 DNS",text:$model.primary).disabled(!model.dnsLoaded || model.busy)
                    TextField("Secondary IPv4 DNS",text:$model.secondary).disabled(!model.dnsLoaded || model.busy)
                    Text("Firmware DNS mode: " + model.dnsMode + " (preserved). This does not change ISP/WAN DNS. Clients may need a DHCP lease renewal.").font(.caption)
                    Button("Apply DNS…") { confirmDNS = true }.disabled(!model.dnsLoaded || model.busy || !RouterCodec.ipv4(model.primary) || !RouterCodec.ipv4(model.secondary))
                }
                Section("Device") {
                    Button("Restart modem…",role:.destructive) { confirmReboot = true }.disabled(!model.running || model.busy)
                    Text(model.message).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped).tabItem { Label("Settings",systemImage:"gear") }
        }.frame(minWidth:760,minHeight:560)
        .alert("Restart modem?",isPresented:$confirmReboot) { Button("Restart",role:.destructive) { Task { await model.reboot() } }; Button("Cancel",role:.cancel) {} } message: { Text("Your internet connection will be interrupted temporarily.") }
        .alert("Change DHCP DNS?",isPresented:$confirmDNS) { Button("Apply") { Task { await model.saveDNS() } }; Button("Cancel",role:.cancel) {} } message: { Text("The app preserves the DHCP range and existing DNS mode. Other devices may be affected.") }
        .task {
            if !model.password.isEmpty && !model.running { model.start() }
            while !Task.isCancelled {
                if model.running { await model.poll() }
                try? await Task.sleep(nanoseconds:UInt64((model.running ? model.nextInterval : 1) * 1_000_000_000))
            }
        }
    }

}
@main @MainActor struct LTEMonitorApp: App {
    var body: some Scene { WindowGroup { MonitorView() }.defaultSize(width:1000,height:690) }
}
