import Foundation
import Security
import CryptoKit

struct Sample: Codable, Identifiable {
    var id = UUID()
    let date: Date
    let rsrp: Double?
    let rsrq: Double?
    let rssi: Double?
    let sinr: Double?
    let down: Double?
    let up: Double?
    let latency: Double?
    var routerAPI: Bool? = nil
    var connection: String? = nil
    var cellID: String? = nil
    var band: String? = nil
    static func number(_ string: String?) -> Double? {
        guard let string, let range = string.range(of: "[-+]?[0-9]+(?:\\.[0-9]+)?", options: .regularExpression) else { return nil }
        return Double(string[range])
    }
}
enum LocalStore {
    static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/LTEMonitor", isDirectory: true)
    static func env() -> [String: String] {
        let besideApp = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".env")
        let config = directory.appendingPathComponent(".env")
        let files = [besideApp, config]
        var values: [String: String] = [:]
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.hasPrefix("#"), let eq = trimmed.firstIndex(of: "=") else { continue }
                let key = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                var value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if value.count >= 2 && ((value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'"))) { value = String(value.dropFirst().dropLast()) }
                values[key] = value
            }
        }
        return values.merging(ProcessInfo.processInfo.environment) { _, rhs in rhs }
    }
    static func historyURL(_ address: String) -> URL {
        let hash = SHA256.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("history-" + hash + ".jsonl")
    }
    static func load(_ address: String) -> [Sample] {
        guard let data = try? String(contentsOf: historyURL(address), encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        return data.split(separator: "\n").compactMap { try? decoder.decode(Sample.self, from: Data($0.utf8)) }.filter { $0.date >= cutoff }
    }
    static func append(_ sample: Sample, address: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = historyURL(address)
        if !FileManager.default.fileExists(atPath: url.path) { _ = FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var data = try JSONEncoder().encode(sample); data.append(10)
        try handle.write(contentsOf: data)
    }
    static func prune(_ address: String, samples: [Sample]) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        var data = Data()
        for sample in samples { data.append(try encoder.encode(sample)); data.append(10) }
        let url = historyURL(address)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    static func keychainQuery(address: String, user: String) -> [String: Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"world.negativefive.ltemonitor",kSecAttrAccount as String:address + "|" + user]
    }
    static func password(address: String, user: String) -> String {
        var query = keychainQuery(address: address, user: user)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
    static func savePassword(_ value: String, address: String, user: String) throws {
        let query = keychainQuery(address: address, user: user)
        let attrs = [kSecValueData as String:Data(value.utf8)]
        var status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(attrs) { _, b in b } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw RouterError.message("Keychain save failed: " + String(status)) }
    }
}
