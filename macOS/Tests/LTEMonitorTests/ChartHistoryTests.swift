import XCTest
@testable import LTEMonitor

final class ChartHistoryTests: XCTestCase {
    private func sample(_ second: Double,_ value: Double?) -> Sample {
        Sample(date:Date(timeIntervalSince1970:second),rsrp:value,rsrq:nil,rssi:nil,sinr:nil,down:nil,up:nil,latency:nil)
    }
    func testMissingDataAndSleepBreakLines() {
        let samples = [sample(0,-90),sample(10,-91),sample(20,nil),sample(30,-92),sample(200,-93)]
        let result = ChartHistory.points(samples,key:\.rsrp,maxGap:60)
        XCTAssertEqual(result.map(\.segment),[0,0,1,2])
        XCTAssertEqual(result.map(\.isolated),[false,false,true,true])
    }
    func testDownsamplingPreservesExtremes() {
        let samples = (0..<1000).map { sample(Double($0),$0 == 321 ? -120 : ($0 == 678 ? -60 : -90)) }
        let result = ChartHistory.points(samples,key:\.rsrp,maxGap:60,budget:100)
        XCTAssertTrue(result.contains { $0.value == -120 })
        XCTAssertTrue(result.contains { $0.value == -60 })
        XCTAssertLessThanOrEqual(result.count,102)
        XCTAssertEqual(result.first?.date,samples.first?.date)
        XCTAssertEqual(result.last?.date,samples.last?.date)
    }
    func testNearest() {
        let samples = [sample(0,-90),sample(10,-80),sample(20,-70)]
        XCTAssertEqual(ChartHistory.nearest(samples,to:Date(timeIntervalSince1970:13))?.rsrp,-80)
        XCTAssertNil(ChartHistory.nearest([],to:Date()))
    }
}
