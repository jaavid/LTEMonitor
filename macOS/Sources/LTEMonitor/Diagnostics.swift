import Foundation

struct PingResult: Equatable {
    let sent: Int
    let received: Int
    let loss: Double
    let average: Double?
    let deviation: Double?
}
struct DNSResult: Equatable {
    let status: String
    let milliseconds: Double?
    let hasAnswer: Bool
    var resolved: Bool { status == "NOERROR" && hasAnswer }
}
enum ProbeParser {
    static func captures(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in:text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            guard let range = Range(match.range(at:index), in:text) else { return "" }
            return String(text[range])
        }
    }
    static func ping(_ text: String) -> PingResult? {
        guard let counts = captures(#"(\d+) packets transmitted, (\d+) packets received, ([\d.]+)% packet loss"#,text),
              let sent = Int(counts[0]), let received = Int(counts[1]), let loss = Double(counts[2]),
              sent > 0, received >= 0, received <= sent, (0...100).contains(loss) else { return nil }
        let timing = captures(#"min/avg/max/(?:stddev|mdev) = ([\d.]+)/([\d.]+)/([\d.]+)/([\d.]+) ms"#,text)
        return PingResult(sent:sent,received:received,loss:loss,average:timing.flatMap { Double($0[1]) },deviation:timing.flatMap { Double($0[3]) })
    }
    static func resolvedIPv4(_ text: String) -> String? {
        for line in text.components(separatedBy:.newlines) {
            let parts = line.split(separator:":",maxSplits:1)
            guard parts.count == 2, parts[0].trimmingCharacters(in:.whitespaces) == "ip_address" else { continue }
            let candidate = parts[1].trimmingCharacters(in:.whitespaces)
            if RouterCodec.ipv4(candidate) { return candidate }
        }
        return nil
    }
    static func dns(_ text: String) -> DNSResult? {
        guard let header = captures(#"status: ([A-Z]+)"#,text),
              let count = captures(#"ANSWER: (\d+)"#,text), let answers = Int(count[0]) else { return nil }
        let time = captures(#"Query time: (\d+) msec"#,text).flatMap { Double($0[0]) }
        return DNSResult(status:header[0],milliseconds:time,hasAnswer:answers > 0)
    }
}
enum NetworkProbe {
    // No shell, no user-supplied flags. Keep the probes bounded and run only on request.
    private static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 8) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath:executable)
        process.arguments = arguments
        // Do not pass .env or process credentials to diagnostic subprocesses.
        process.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LC_ALL":"C"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+timeout,execute:watchdog)
            defer { watchdog.cancel() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data:data,encoding:.utf8)
        } catch { return nil }
    }
    static func resolveIPv4(_ host: String, lookup: (String) -> String? = { name in
        run("/usr/bin/dscacheutil",["-q","host","-a","name",name],timeout:3)
    }) -> String? {
        if RouterCodec.ipv4(host) { return host }
        guard host.range(of:#"^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$"#,options:.regularExpression) != nil else { return nil }
        return lookup(host).flatMap { ProbeParser.resolvedIPv4($0) }
    }
    static func ping(_ address: String) -> PingResult? {
        guard RouterCodec.ipv4(address) else { return nil }
        guard let text = run("/sbin/ping",["-n","-c","3","-W","1000","-t","5",address]) else { return nil }
        return ProbeParser.ping(text)
    }
    static func dns() -> DNSResult? {
        guard let text = run("/usr/bin/dig",["-r","example.com.","A","+time=2","+tries=1","+noall","+comments","+answer","+stats"]) else { return nil }
        return ProbeParser.dns(text)
    }
}
struct DiagnosticReport {
    let date: Date
    let routerHost: String?
    let router: PingResult?
    let internet: PingResult?
    let dns: DNSResult?
    static func collect(routerURL: String) -> DiagnosticReport {
        let host = URL(string:routerURL)?.host
        return DiagnosticReport(date:Date(),routerHost:host,router:host.flatMap { NetworkProbe.resolveIPv4($0) }.flatMap { NetworkProbe.ping($0) },internet:NetworkProbe.ping("1.1.1.1"),dns:NetworkProbe.dns())
    }
    static func collect(gateway: String?) -> DiagnosticReport {
        DiagnosticReport(date:Date(),routerHost:gateway,router:gateway.flatMap { NetworkProbe.ping($0) },internet:NetworkProbe.ping("1.1.1.1"),dns:NetworkProbe.dns())
    }
    var assessment: String {
        if let router, router.received == 0 {
            return "The router did not answer ICMP. Check local connectivity; some routers block ping."
        }
        if let internet, internet.received == 0 {
            return "The public IP did not answer ICMP. Internet routing or ICMP filtering may be involved."
        }
        if let dns, !dns.resolved {
            return "The DNS query returned no successful answer. Check resolver settings."
        }
        if router == nil || internet == nil || dns == nil {
            return "At least one probe produced no usable result. This is not proof of an outage."
        }
        if let router, let internet, router.loss > 0 || internet.loss > 0 {
            return "Packet loss was observed in this small sample. Repeat the test to confirm."
        }
        return "These three checks succeeded. They do not prove that every internet service is reachable."
    }
}

struct NetworkEvent: Identifiable {
    let date: Date
    let title: String
    let detail: String
    let warning: Bool
    var id: String { "\(date.timeIntervalSince1970)-\(title)" }
}
enum NetworkHistory {
    static func events(_ samples: [Sample]) -> [NetworkEvent] {
        var result: [NetworkEvent] = []
        for (old,new) in zip(samples,samples.dropFirst()) {
            let gap = new.date.timeIntervalSince(old.date)
            guard gap >= 0, gap <= 180 else { continue }
            if let before = old.routerAPI, let after = new.routerAPI, before != after {
                result.append(NetworkEvent(date:new.date,title:after ? "Router API recovered" : "Router API unavailable",detail:after ? "The status request succeeded again." : "A status request failed; the cause is not established.",warning:!after))
            }
            guard old.routerAPI == true, new.routerAPI == true else { continue }
            for (title,before,after) in [("Cell changed",old.cellID,new.cellID),("Band changed",old.band,new.band),("Connection state changed",old.connection,new.connection)] {
                guard let before, let after, !before.isEmpty, !after.isEmpty, before != after else { continue }
                result.append(NetworkEvent(date:new.date,title:title,detail:before + " → " + after,warning:false))
            }
        }
        return result
    }
    private static func cell(_ value: String?) -> String {
        guard let value else { return "" }
        // Neutralize spreadsheet formula prefixes in firmware-supplied strings.
        let safe = value.trimmingCharacters(in:.whitespacesAndNewlines)
        let escaped = ["=","+","-","@"].contains(String(safe.prefix(1))) ? "'" + value : value
        return "\"" + escaped.replacingOccurrences(of:"\"",with:"\"\"") + "\""
    }
    static func csv(_ samples: [Sample]) -> String {
        let iso = ISO8601DateFormatter()
        var lines = ["timestamp,rsrp_dbm,rsrq_db,rssi_dbm,sinr_db,download_mbps,upload_mbps,router_api_ms,router_api_ok,connection,cell_id,band"]
        for sample in samples {
            let metrics = [sample.rsrp,sample.rsrq,sample.rssi,sample.sinr,sample.down,sample.up,sample.latency].map { value in
                value.map { String($0) } ?? ""
            }
            var fields = [iso.string(from:sample.date)] + metrics
            fields.append(sample.routerAPI.map { $0 ? "true" : "false" } ?? "")
            fields += [cell(sample.connection),cell(sample.cellID),cell(sample.band)]
            lines.append(fields.joined(separator:","))
        }
        return lines.joined(separator:"\n") + "\n"
    }
}
