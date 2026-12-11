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
            let point = Sample(date:Date(),rsrp:Sample.number(sig?["rsrp"]),rsrq:Sample.number(sig?["rsrq"]),rssi:Sample.number(sig?["rssi"]),sinr:Sample.number(sig?["sinr"]),down:Sample.number(traffic?["CurrentDownloadRate"]).map{$0 * 8 / 1_000_000},up:Sample.number(traffic?["CurrentUploadRate"]).map{$0 * 8 / 1_000_000},latency:latency)
            try store(point)
            failures = 0; message = sig == nil || traffic == nil ? "Connected · Some metrics unavailable" : "Connected"
        } catch {
            failures += 1; signal = [:]; status = [:]; dnsLoaded = false
            message = "Unavailable: " + error.localizedDescription
            let point = Sample(date:Date(),rsrp:nil,rsrq:nil,rssi:nil,sinr:nil,down:nil,up:nil,latency:nil)
            do { try store(point) } catch { message += " · History write failed" }
            if let routerError = error as? RouterError, case .authentication = routerError { running = false; self.router = nil; message += " · Monitoring paused; check credentials" }
        }
    }
    private func store(_ point: Sample) throws {
        samples.append(point)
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
    var window: [Sample] {
        let values = model.samples.filter { $0.date >= Date().addingTimeInterval(-hours * 3600) }
        let step = max(1, (values.count + 7999) / 8000)
        return stride(from:0,to:values.count,by:step).map { values[$0] }
    }
    var body: some View {
        TabView {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    HStack { Text("LTE Monitor").font(.largeTitle.bold()); Spacer(); Text(model.message).font(.callout).foregroundStyle(.secondary) }
                    HStack {
                        Button(model.running ? "Stop" : "Connect") { if model.running { model.stop() } else { model.start() } }.disabled(model.busy)
                        Button("Refresh") { Task { await model.poll() } }.disabled(!model.running || model.busy)
                        Spacer()
                        Picker("Range",selection:$hours) { Text("15 min").tag(0.25); Text("1 hour").tag(1.0); Text("24 hours").tag(24.0); Text("7 days").tag(168.0) }.pickerStyle(.segmented).frame(maxWidth:330)
                    }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:145))],spacing:10) {
                        metric("RSRP",model.signal["rsrp"]); metric("RSRQ",model.signal["rsrq"]); metric("SINR",model.signal["sinr"]); metric("RSSI",model.signal["rssi"])
                        metric("Band",model.signal["band"]); metric("Cell ID",model.signal["cell_id"]); metric("PCI",model.signal["pci"]); metric("Connection",model.status["ConnectionStatus"] == "901" ? "Connected" : model.status["ConnectionStatus"])
                    }
                    chart("RSRP (dBm)",\.rsrp)
                    chart("SINR (dB)",\.sinr)
                    chart("Download (Mbps)",\.down)
                    chart("Upload (Mbps)",\.up)
                    chart("Router API response (ms)",\.latency)
                    Text("Local API response time is not internet ping. Missing samples appear as gaps. History: 7 days, only while the app runs.").font(.caption).foregroundStyle(.secondary)
                }.padding(20)
            }.tabItem { Label("Overview",systemImage:"chart.xyaxis.line") }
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
    func metric(_ label:String,_ value:String?) -> some View {
        VStack(alignment:.leading,spacing:5) { Text(label).font(.caption).foregroundStyle(.secondary); Text(value ?? "—").font(.title2.monospacedDigit()).lineLimit(1) }.frame(maxWidth:.infinity,alignment:.leading).padding(12).background(.quaternary,in:RoundedRectangle(cornerRadius:10))
    }
    func chart(_ label:String,_ path:KeyPath<Sample,Double?>) -> some View {
        let points = window
        return GroupBox(label) {
            Chart {
                ForEach(points) { sample in
                    if let value = sample[keyPath:path] { PointMark(x:.value("Time",sample.date),y:.value(label,value)).symbolSize(7) }
                }
            }.frame(height:120).chartXScale(domain:Date().addingTimeInterval(-hours * 3600)...Date())
        }
    }
}
@main @MainActor struct LTEMonitorApp: App {
    var body: some Scene { WindowGroup { MonitorView() }.defaultSize(width:900,height:750) }
}
