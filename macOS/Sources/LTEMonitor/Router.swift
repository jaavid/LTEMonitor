import Foundation
import CryptoKit
import Darwin

enum RouterError: LocalizedError {
    case message(String)
    case authentication(String)
    var errorDescription: String? { switch self { case .message(let text), .authentication(let text): return text } }
}
struct RouterXML {
    var root: String
    var fields: [String: String]
    var value: String
}
final class XMLReader: NSObject, XMLParserDelegate {
    private var stack: [String] = []
    private var text = ""
    private var result = RouterXML(root: "", fields: [:], value: "")
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes attributeDict: [String: String]) {
        stack.append(elementName); text = ""
        if stack.count == 1 { result.root = elementName }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if stack.count == 2 { result.fields[elementName] = v }
        if stack.count == 1 && result.fields.isEmpty { result.value = v }
        _ = stack.popLast(); text = ""
    }
    static func parse(_ data: Data) throws -> RouterXML {
        let reader = XMLReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), ["response", "error"].contains(reader.result.root) else { throw RouterError.message("Unexpected router response") }
        return reader.result
    }
}
enum RouterCodec {
    static func hash(_ s: String) -> String {
        let hex = SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
        return Data(hex.utf8).base64EncodedString()
    }
    static func password(user: String, password: String, token: String) -> String {
        hash(user + hash(password) + token)
    }
    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
    }
    static func xml(_ fields: [String: String]) -> Data {
        var document = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><request>"
        for key in fields.keys.sorted() {
            guard let value = fields[key] else { continue }
            let escaped = escape(value)
            document += "<\(key)>\(escaped)</\(key)>"
        }
        document += "</request>"
        return Data(document.utf8)
    }
    static func ipv4(_ value: String) -> Bool {
        var addr = in_addr()
        return value.withCString { inet_pton(AF_INET, $0, &addr) == 1 }
    }
    static func dnsPayload(existing: [String: String], primary: String, secondary: String) throws -> [String: String] {
        let required = ["DhcpIPAddress","DhcpLanNetmask","DhcpStatus","DhcpStartIPAddress","DhcpEndIPAddress","DhcpLeaseTime","DnsStatus","PrimaryDns","SecondaryDns"]
        guard required.allSatisfy({ existing[$0] != nil }), existing["ShowDnsSetting"] != "0" else { throw RouterError.message("DNS editing is not supported by this firmware") }
        guard ipv4(primary), ipv4(secondary) else { throw RouterError.message("Enter two valid IPv4 DNS addresses") }
        var result = existing.filter { required.contains($0.key) || $0.key == "ShowDnsSetting" }
        result["PrimaryDns"] = primary; result["SecondaryDns"] = secondary
        return result
    }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
actor HuaweiRouter {
    private let base: URL
    private let user: String
    private let password: String
    private var token = ""
    private var cookie = ""
    private var loggedIn = false
    private let session: URLSession
    private let network: LinkIdentity?
    private var invalidated = false
    init(address: String, user: String, password: String, network: LinkIdentity? = nil) throws {
        guard let url = URL(string: address), let scheme = url.scheme, ["http","https"].contains(scheme), url.host != nil, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil, ["","/"].contains(url.path) else { throw RouterError.message("Enter the router base URL, e.g. http://192.168.8.1") }
        self.base = url; self.user = user; self.password = password; self.network = network
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 5; config.timeoutIntervalForResource = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }
    func invalidate() {
        invalidated = true; loggedIn = false; cookie = ""; token = ""
        session.invalidateAndCancel()
    }
    private func request(_ path: String, body: [String: String]? = nil) async throws -> RouterXML {
        guard !invalidated, network == nil || network == LinkIdentity.current() else { throw RouterError.message("Network changed; reconnect manually") }
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = body == nil ? "GET" : "POST"
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if !token.isEmpty { req.setValue(token, forHTTPHeaderField: "__RequestVerificationToken") }
        if let body { req.httpBody = RouterCodec.xml(body); req.setValue("application/xml; charset=UTF-8", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw RouterError.message("Router HTTP request failed") }
        if let c = http.value(forHTTPHeaderField: "Set-Cookie"), let first = c.split(separator: ";").first { cookie = String(first) }
        for key in ["__RequestVerificationTokenone","__RequestVerificationToken"] {
            if let t = http.value(forHTTPHeaderField: key), !t.isEmpty { token = t; break }
        }
        let xml = try XMLReader.parse(data)
        return xml
    }
    private func login() async throws {
        guard !password.isEmpty else { throw RouterError.authentication("Enter the router password") }
        loggedIn = false; cookie = ""; token = ""
        let sessionInfo = try await request("api/webserver/SesTokInfo")
        guard let t = sessionInfo.fields["TokInfo"], !t.isEmpty, let c = sessionInfo.fields["SesInfo"], !c.isEmpty else { throw RouterError.message("Unsupported session API") }
        token = t; cookie = c
        let reply = try await request("api/user/login", body: ["Username":user,"Password":RouterCodec.password(user:user,password:password,token:t),"password_type":"4"])
        guard reply.root == "response", reply.value == "OK" else { throw RouterError.authentication("Login rejected (code " + (reply.fields["code"] ?? "unknown") + "). Check credentials and firmware authentication support.") }
        loggedIn = true
    }
    func get(_ path: String) async throws -> [String: String] {
        if !loggedIn { try await login() }
        var response = try await request(path)
        if response.root == "error", ["100003","125001","125002","125003"].contains(response.fields["code"] ?? "") {
            loggedIn = false; try await login(); response = try await request(path)
        }
        guard response.root == "response" else { throw RouterError.message("Router API error: " + (response.fields["code"] ?? "unknown")) }
        return response.fields
    }
    private func write(_ path: String, fields: [String: String]) async throws {
        if !loggedIn { try await login() }
        let response = try await request(path, body: fields)
        guard response.root == "response", response.value == "OK" else { loggedIn = false; throw RouterError.message("Router rejected change: " + (response.fields["code"] ?? "unknown")) }
    }
    func reboot() async throws {
        defer { loggedIn = false }
        try await write("api/device/control", fields: ["Control":"1"])
    }
    func dns() async throws -> [String: String] { try await get("api/dhcp/settings") }
    func setDNS(primary: String, secondary: String) async throws {
        let old = try await dns()
        let fields = try RouterCodec.dnsPayload(existing: old, primary: primary, secondary: secondary)
        try await write("api/dhcp/settings", fields: fields)
        let updated = try await dns()
        guard updated["PrimaryDns"] == primary, updated["SecondaryDns"] == secondary else { throw RouterError.message("DNS change not verified. Check the router settings.") }
    }
}
