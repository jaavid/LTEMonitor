import Foundation
import Network
import SystemConfiguration
import CoreWLAN
import Darwin
import SwiftUI

struct LinkIdentity: Codable, Equatable {
    let interface: String?
    let gateway: String?
    let address: String?
    let ssid: String?
    var label: String { ssid ?? interface ?? "Unknown network" }
    static func current() -> LinkIdentity {
        func dictionary(_ key: String) -> [String:Any] {
            SCDynamicStoreCopyValue(nil,key as CFString) as? [String:Any] ?? [:]
        }
        let ipv4 = dictionary("State:/Network/Global/IPv4")
        let useIPv4 = ipv4["PrimaryInterface"] != nil
        let global = useIPv4 ? ipv4 : dictionary("State:/Network/Global/IPv6")
        let name = global["PrimaryInterface"] as? String
        let service = global["PrimaryService"] as? String
        let family = useIPv4 ? "IPv4" : "IPv6"
        let addresses = service.map { dictionary("State:/Network/Service/\($0)/\(family)")["Addresses"] as? [String] } ?? nil
        let ssid = name.flatMap { CWWiFiClient.shared().interface(withName:$0)?.ssid() }
        return LinkIdentity(interface:name,gateway:global["Router"] as? String,address:addresses?.first,ssid:ssid)
    }
}
struct InterfaceCounters {
    let received: UInt64
    let sent: UInt64
    static func read(_ name: String?) -> InterfaceCounters? {
        guard let name else { return nil }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return nil }
        defer { freeifaddrs(head) }
        var node: UnsafeMutablePointer<ifaddrs>? = head
        while let current = node {
            let item = current.pointee
            node = item.ifa_next
            guard let address = item.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
                  String(cString:item.ifa_name) == name, let data = item.ifa_data else { continue }
            let counters = data.assumingMemoryBound(to:if_data.self).pointee
            return InterfaceCounters(received:UInt64(counters.ifi_ibytes),sent:UInt64(counters.ifi_obytes))
        }
        return nil
    }
    func rates(since previous: InterfaceCounters, seconds: Double) -> (down:Double,up:Double)? {
        guard seconds > 0, seconds <= 30, received >= previous.received, sent >= previous.sent else { return nil }
        return (Double(received-previous.received)*8/seconds/1_000_000,Double(sent-previous.sent)*8/seconds/1_000_000)
    }
}
struct LinkRecord: Codable, Identifiable {
    var id = UUID()
    let date: Date
    let identity: LinkIdentity
    let transport: String
    let available: Bool
    var down: Double? = nil
    var up: Double? = nil
    var wifiRSSI: Double? = nil
    var gatewayRTT: Double? = nil
    var gatewayLoss: Double? = nil
    var internetRTT: Double? = nil
    var internetLoss: Double? = nil
    var dnsMS: Double? = nil
    var dnsOK: Bool? = nil
    var isProbe = false
    var chartSample: Sample {
        Sample(id:id,date:date,rsrp:nil,rsrq:nil,rssi:wifiRSSI,sinr:nil,down:down,up:up,latency:internetRTT)
    }
    var lossSample: Sample {
        Sample(id:id,date:date,rsrp:nil,rsrq:nil,rssi:nil,sinr:nil,down:internetLoss,up:gatewayLoss,latency:dnsMS)
    }
}
enum LinkHistory {
    static let url = LocalStore.directory.appendingPathComponent("linkwatch-network.jsonl")
    static func load() -> [LinkRecord] {
        guard let text = try? String(contentsOf:url,encoding:.utf8) else { return [] }
        let cutoff = Date().addingTimeInterval(-7*86400)
        let decoder = JSONDecoder()
        return text.split(separator:"\n").compactMap { try? decoder.decode(LinkRecord.self,from:Data($0.utf8)) }.filter { $0.date >= cutoff }.sorted { $0.date < $1.date }
    }
    static func save(_ records: [LinkRecord]) throws {
        try FileManager.default.createDirectory(at:LocalStore.directory,withIntermediateDirectories:true)
        let encoder = JSONEncoder()
        var data = Data()
        for record in records { data.append(try encoder.encode(record)); data.append(10) }
        try data.write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
    static func append(_ record: LinkRecord) throws {
        try FileManager.default.createDirectory(at:LocalStore.directory,withIntermediateDirectories:true)
        if !FileManager.default.fileExists(atPath:url.path) {
            _ = FileManager.default.createFile(atPath:url.path,contents:nil,attributes:[.posixPermissions:0o600])
        }
        let handle = try FileHandle(forWritingTo:url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var data = try JSONEncoder().encode(record); data.append(10)
        try handle.write(contentsOf:data)
    }
    static func csv(_ records: [LinkRecord]) -> String {
        func text(_ value: String?) -> String {
            guard let value else { return "" }
            let first = value.trimmingCharacters(in:.whitespacesAndNewlines).prefix(1)
            let safe = ["=","+","-","@"].contains(String(first)) ? "'" + value : value
            return "\"" + safe.replacingOccurrences(of:"\"",with:"\"\"") + "\""
        }
        let iso = ISO8601DateFormatter()
        var lines = ["timestamp,kind,transport,interface,ssid,local_address,gateway,path_available,download_mbps,upload_mbps,wifi_rssi_dbm,gateway_rtt_ms,gateway_loss_percent,internet_rtt_ms,internet_loss_percent,dns_ms,dns_ok"]
        for r in records {
            var fields = [iso.string(from:r.date),r.isProbe ? "probe" : "sample",text(r.transport),text(r.identity.interface),text(r.identity.ssid),text(r.identity.address),text(r.identity.gateway),String(r.available)]
            let metrics = [r.down,r.up,r.wifiRSSI,r.gatewayRTT,r.gatewayLoss,r.internetRTT,r.internetLoss,r.dnsMS]
            fields += metrics.map { $0.map { String($0) } ?? "" }
            fields.append(r.dnsOK.map { String($0) } ?? "")
            lines.append(fields.joined(separator:","))
        }
        return lines.joined(separator:"\n") + "\n"
    }
}

@MainActor final class LinkMonitor: ObservableObject {
    @Published private(set) var records: [LinkRecord] = LinkHistory.load()
    @Published private(set) var identity = LinkIdentity.current()
    @Published private(set) var transport = "Detecting"
    @Published private(set) var available = false
    @Published private(set) var checking = false
    @Published private(set) var historyWarning = false
    @Published var automaticChecks = UserDefaults.standard.bool(forKey:"linkwatchAutomaticChecks") {
        didSet { UserDefaults.standard.set(automaticChecks,forKey:"linkwatchAutomaticChecks") }
    }
    private var pathMonitor: NWPathMonitor?
    private var previous: (identity:LinkIdentity,counters:InterfaceCounters,date:Date)?
    private var lastPrune = Date.distantPast
    private var lastProbe = Date.distantPast
    private var generation = 0
    private var onNetworkChange: (() -> Void)?
    private var pathReady = false

    func start(onNetworkChange: @escaping () -> Void) {
        guard pathMonitor == nil else { return }
        self.onNetworkChange = onNetworkChange
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let type = path.usesInterfaceType(.wifi) ? "Wi-Fi / hotspot" : path.usesInterfaceType(.wiredEthernet) ? "Ethernet" : path.usesInterfaceType(.cellular) ? "Cellular" : path.usesInterfaceType(.other) ? "Other / VPN" : "Unknown"
            let ready = path.status == .satisfied
            Task { @MainActor [weak self] in self?.updatePath(available:ready,transport:type) }
        }
        monitor.start(queue:DispatchQueue(label:"linkwatch.path"))
    }
    func stop() {
        pathMonitor?.cancel()
        pathMonitor = nil; pathReady = false; generation += 1
        onNetworkChange = nil; previous = nil
    }
    private func updatePath(available: Bool, transport: String) {
        guard pathMonitor != nil else { return }
        if pathReady { networkChanged() }
        pathReady = true
        self.available = available
        self.transport = available ? transport : "No available path"
        identity = LinkIdentity.current()
    }
    private func networkChanged() {
        generation += 1; previous = nil; lastProbe = .distantPast
        onNetworkChange?()
    }
    func tick() {
        guard pathReady else { return }
        let now = Date()
        let current = LinkIdentity.current()
        if current != identity { networkChanged(); identity = current }
        let counters = available ? InterfaceCounters.read(current.interface) : nil
        var record = LinkRecord(date:now,identity:current,transport:transport,available:available)
        if let counters {
            if let previous, previous.identity == current, let rates = counters.rates(since:previous.counters,seconds:now.timeIntervalSince(previous.date)) {
                record.down = rates.down; record.up = rates.up
            }
            previous = (current,counters,now)
        } else { previous = nil }
        if available, transport == "Wi-Fi / hotspot", let name = current.interface,
           let wifi = CWWiFiClient.shared().interface(withName:name) {
            let value = wifi.rssiValue()
            if value < 0 { record.wifiRSSI = Double(value) }
        }
        store(record)
        if automaticChecks, available, !checking, now.timeIntervalSince(lastProbe) >= 60 {
            Task { await check() }
        }
    }
    func check() async {
        guard !checking, available else { return }
        checking = true; defer { checking = false }
        let current = identity
        let kind = transport
        let epoch = generation
        lastProbe = Date()
        let report = await Task.detached(priority:.utility) { DiagnosticReport.collect(gateway:current.gateway) }.value
        guard generation == epoch, identity == current, LinkIdentity.current() == current, available else { return }
        var record = LinkRecord(date:Date(),identity:current,transport:kind,available:true)
        record.isProbe = true
        record.gatewayRTT = report.router?.average; record.gatewayLoss = report.router?.loss
        record.internetRTT = report.internet?.average; record.internetLoss = report.internet?.loss
        record.dnsMS = report.dns?.milliseconds; record.dnsOK = report.dns?.resolved
        store(record)
    }
    private func store(_ record: LinkRecord) {
        records.append(record)
        do {
            if Date().timeIntervalSince(lastPrune) > 3600 || historyWarning {
                records = records.filter { $0.date >= Date().addingTimeInterval(-7*86400) }.sorted { $0.date < $1.date }
                try LinkHistory.save(records)
                lastPrune = Date()
            } else { try LinkHistory.append(record) }
            historyWarning = false
        } catch { historyWarning = true }
    }
}
