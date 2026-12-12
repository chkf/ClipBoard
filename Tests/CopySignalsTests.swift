import XCTest

final class CopySignalsTests: XCTestCase {
    func testCallbacksAreOneShotAndExpireOnStopOrTimeout() throws {
        var signals = CopySignals()
        let now = Date()
        XCTAssertNil(signals.signal(now: now))
        signals.start()
        let a = try XCTUnwrap(signals.signal(now: now))
        XCTAssertNil(signals.signal(now: now.addingTimeInterval(0.03)))
        let b = try XCTUnwrap(signals.signal(now: now.addingTimeInterval(1)))
        XCTAssertEqual(signals.count, 2)
        XCTAssertEqual(signals.claim(now: now.addingTimeInterval(2))?.id, a.id)
        XCTAssertEqual(signals.claim(now: now.addingTimeInterval(2))?.id, b.id)
        XCTAssertNil(signals.claim(now: now.addingTimeInterval(2)))
        let failed = try XCTUnwrap(signals.signal(now: now.addingTimeInterval(3)))
        signals.discard(failed.id)
        XCTAssertNil(signals.claim(now: now.addingTimeInterval(4)))
        XCTAssertNotNil(signals.signal(now: now.addingTimeInterval(5)))
        XCTAssertNil(signals.claim(now: now.addingTimeInterval(36)))
        XCTAssertNotNil(signals.signal(now: now.addingTimeInterval(38)))
        signals.stop()
        XCTAssertNil(signals.claim(now: now.addingTimeInterval(39)))
        signals.start()
        XCTAssertEqual(signals.count, 0)
        XCTAssertNil(signals.claim(now: now.addingTimeInterval(40)))
    }
}
