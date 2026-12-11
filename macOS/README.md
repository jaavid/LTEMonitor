# LinkWatch for macOS

A standalone SwiftUI network monitor for Apple Silicon Macs on Wi-Fi, phone hotspots and Ethernet, with optional Huawei HiLink modem controls. No browser, web server, Docker, external runtime or database. The legacy C++/Angular implementation remains in the repository for reference and is not built by this workflow.

## Run
Requires macOS 13 or later. Open the DMG from Releases, drag LinkWatch to Applications, then launch it. General network monitoring starts without credentials. Connect manually to the trusted Huawei modem network and enter the router URL, username and password. Existing configuration and modem history remain under the previous LTEMonitor folder. Quit the old application before using LinkWatch. Passwords may be saved to macOS Keychain. Alternatively create `~/Library/Application Support/LTEMonitor/.env` (chmod 600) using .env.example, or put .env beside the application. Process environment overrides both. Never commit secrets.

## Features
Live modem signal, band/cell/PCI where exposed by firmware, traffic, local API response timing, seven-day local JSONL history, DHCP DNS editing with validation and read-back, confirmed reboot. DNS editing preserves the current DHCP and DNS mode; it is not WAN DNS or a DNS-mode switch. Reboot can disconnect clients. The application does not automatically retry writes.

Supports legacy password_type=4 Huawei login. Newer SCRAM-only models and alternate APIs require further work. Missing telemetry is not fabricated. History is collected only while the app is running and retained for seven days. Diagnostics adds on-demand IPv4 ICMP checks to the configured router and 1.1.1.1, a DNS query via dig, a transition timeline from newly collected metadata, and local CSV history export. RTT standard deviation is shown as a variability indicator. The Network tab records interface traffic and available Wi-Fi signal every ten seconds, network sessions, and optional on-demand or once-per-minute ICMP and DNS checks. The external checks are off by default. Local network names may be unavailable due to macOS privacy restrictions; hotspot cellular signal is not exposed. Export general history separately from modem history. Firmware-specific band writes are not supported.

## Build
```sh
cd macOS
swift test
swift run
```
The Actions workflow targets Apple Silicon (arm64, including M2) only. Pull requests run tests without packaging; merges to master create the first prerelease and version tags create subsequent releases. The DMG is named LinkWatch-<version>-arm64.dmg. The first release is ad-hoc signed, not notarized. Gatekeeper may require explicit approval in Privacy & Security; do not bypass security for untrusted binaries.

## Old PRs
#1 merged credentials masking. #2, #3, #4 target the retired HTTP/Angular architecture, not the native app. Keep the legacy sources until the native path has passed real-device acceptance testing.
