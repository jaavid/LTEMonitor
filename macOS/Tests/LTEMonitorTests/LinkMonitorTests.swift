import XCTest
@testable import LTEMonitor

final class LinkMonitorTests: XCTestCase {
    func testRateResetsAndSleepDoNotFabricateTraffic() {
        let previous = InterfaceCounters(received:1000,sent:2000)
        let next = InterfaceCounters(received:126000,sent:252000)
        let rates = next.rates(since:previous,seconds:1)
        XCTAssertEqual(rates?.down,1)
        XCTAssertEqual(rates?.up,2)
        XCTAssertNil(next.rates(since:previous,seconds:0))
        XCTAssertNil(next.rates(since:previous,seconds:31))
        XCTAssertNil(previous.rates(since:next,seconds:1))
    }
    func testNetworkRecordsKeepDistinctIdentityAndCSV() throws {
        let home = LinkIdentity(interface:"en0",gateway:"192.168.8.1",address:"192.168.8.2",ssid:"Home")
        let other = LinkIdentity(interface:"en0",gateway:"192.168.8.1",address:"192.168.8.2",ssid:"=Other")
        XCTAssertNotEqual(home,other)
        var record = LinkRecord(date:Date(),identity:other,transport:"Wi-Fi / hotspot",available:true)
        record.isProbe = true
        record.internetLoss = 100
        let decoded = try JSONDecoder().decode(LinkRecord.self,from:JSONEncoder().encode(record))
        XCTAssertEqual(decoded.identity,other)
        XCTAssertNil(decoded.internetRTT)
        XCTAssertEqual(decoded.lossSample.down,100)
        XCTAssertTrue(LinkHistory.csv([decoded]).contains("\"'=Other\""))
    }
}
