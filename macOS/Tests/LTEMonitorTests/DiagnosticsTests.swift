import XCTest
@testable import LTEMonitor

final class DiagnosticsTests: XCTestCase {
    func testPingAndDNSResultsDoNotInventData() {
        let ping = ProbeParser.ping("3 packets transmitted, 2 packets received, 33.3% packet loss\nround-trip min/avg/max/stddev = 10.1/15.0/19.9/4.9 ms")
        XCTAssertEqual(ping?.received,2)
        XCTAssertEqual(ping?.loss,33.3)
        XCTAssertEqual(ping?.average,15)
        XCTAssertEqual(ping?.deviation,4.9)
        let loss = ProbeParser.ping("3 packets transmitted, 0 packets received, 100.0% packet loss")
        XCTAssertEqual(loss?.loss,100)
        XCTAssertNil(loss?.average)
        XCTAssertNil(ProbeParser.ping("ping: network unreachable"))
        XCTAssertEqual(ProbeParser.dns(";; ->>HEADER<<- status: NOERROR, id: 123\n;; flags: qr; ANSWER: 1\n;; Query time: 12 msec")?.resolved,true)
        XCTAssertEqual(ProbeParser.dns("status: NXDOMAIN\nANSWER: 0\nQuery time: 5 msec")?.resolved,false)
        XCTAssertNil(ProbeParser.dns("connection timed out"))
    }
    func testHistoryCompatibilityTransitionsAndCSV() throws {
        let legacy = Data(#"{"id":"48C1C51D-FA7A-43DA-9A13-CB92309E1F7D","date":0,"rsrp":-90}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(Sample.self,from:legacy).routerAPI)
        func sample(_ time: Double,_ ok: Bool?,_ cell: String?) -> Sample {
            Sample(date:Date(timeIntervalSince1970:time),rsrp:nil,rsrq:nil,rssi:nil,sinr:nil,down:nil,up:nil,latency:nil,routerAPI:ok,cellID:cell)
        }
        let values = [sample(0,nil,nil),sample(10,true,"123"),sample(20,true,"456"),sample(30,false,nil),sample(40,true,"456"),sample(400,false,nil)]
        XCTAssertEqual(NetworkHistory.events(values).map(\.title),["Cell changed","Router API unavailable","Router API recovered"])
        let csv = NetworkHistory.csv([sample(0,true,"=1+1")])
        XCTAssertTrue(csv.contains("\"'=1+1\""))
        XCTAssertTrue(csv.contains(",,,,,,,,true,"))
    }
}
