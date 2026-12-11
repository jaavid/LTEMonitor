// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "LTEMonitor", platforms: [.macOS(.v13)], products: [.executable(name: "LTEMonitor", targets: ["LTEMonitor"])], targets: [.executableTarget(name: "LTEMonitor"), .testTarget(name: "LTEMonitorTests", dependencies: ["LTEMonitor"])])
