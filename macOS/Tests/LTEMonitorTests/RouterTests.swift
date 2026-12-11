import XCTest
@testable import LTEMonitor
final class RouterTests: XCTestCase {
    func testXML() throws {
        let result = try XMLReader.parse(Data("<response><rsrp>-91dBm</rsrp><sinr>15dB</sinr></response>".utf8))
        XCTAssertEqual(result.fields["rsrp"],"-91dBm")
        XCTAssertEqual(Sample.number(result.fields["rsrp"]),-91)
        XCTAssertEqual(try XMLReader.parse(Data("<response>OK</response>".utf8)).value,"OK")
        XCTAssertThrowsError(try XMLReader.parse(Data("<html/>".utf8)))
        XCTAssertEqual(RouterCodec.escape("a<&"),"a&lt;&amp;")
    }
    func testDNSPreservation() throws {
        let old = ["DhcpIPAddress":"192.168.8.1","DhcpLanNetmask":"255.255.255.0","DhcpStatus":"1","DhcpStartIPAddress":"192.168.8.100","DhcpEndIPAddress":"192.168.8.200","DhcpLeaseTime":"86400","DnsStatus":"0","PrimaryDns":"1.1.1.1","SecondaryDns":"1.0.0.1"]
        let new = try RouterCodec.dnsPayload(existing:old,primary:"8.8.8.8",secondary:"8.8.4.4")
        XCTAssertEqual(new["DhcpStartIPAddress"],old["DhcpStartIPAddress"])
        XCTAssertEqual(new["DnsStatus"],old["DnsStatus"])
        XCTAssertEqual(new["PrimaryDns"],"8.8.8.8")
        XCTAssertThrowsError(try RouterCodec.dnsPayload(existing:old,primary:"bad",secondary:"8.8.4.4"))
        XCTAssertThrowsError(try RouterCodec.dnsPayload(existing:[:],primary:"8.8.8.8",secondary:"8.8.4.4"))
    }
}
