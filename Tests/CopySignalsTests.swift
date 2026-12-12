import XCTest

final class CopySignalsTests: XCTestCase {
    func testControlRespectsUserConsentAndMayAlwaysStop() {
        XCTAssertEqual(MonitorControl(running: true, starting: false, manual: false, permitted: false), .stop)
        XCTAssertEqual(MonitorControl(running: false, starting: true, manual: false, permitted: true), .stop)
        XCTAssertEqual(MonitorControl(running: false, starting: false, manual: true, permitted: true), .manual)
        XCTAssertEqual(MonitorControl(running: false, starting: false, manual: false, permitted: false), .permission)
        XCTAssertEqual(MonitorControl(running: false, starting: false, manual: false, permitted: true), .start)
    }

    func testThreeEventsWithNoShortcutCallbackExplainsSetup() throws {
        var progress = MonitorProgress()
        XCTAssertNil(progress.hint(events: 0, saved: 0))
        progress.submitted = 3
        XCTAssertTrue(try XCTUnwrap(progress.hint(events: 3, saved: 0)).contains("通知」自动化"))
        progress.returned = 3
        progress.skipped = 3
        XCTAssertTrue(try XCTUnwrap(progress.hint(events: 3, saved: 0)).contains("有效文本"))
        progress.skipped = 0
        progress.duplicates = 2
        XCTAssertTrue(try XCTUnwrap(progress.hint(events: 3, saved: 1)).contains("相同文本"))
        progress.duplicates = 0
        XCTAssertNil(progress.hint(events: 3, saved: 3))
    }

    func testThreeUnansweredCopiesDoNotSynthesizeText() throws {
        var signals = CopySignals()
        signals.start()
        let now = Date()
        for delay in [0.0, 3, 6] {
            XCTAssertNotNil(signals.signal(now: now.addingTimeInterval(delay)))
        }
        XCTAssertEqual(signals.count, 3)
        XCTAssertNil(signals.claim(now: now.addingTimeInterval(37)))
        XCTAssertEqual(signals.count, 3)
    }

    func testProbeIsIndependentOfRealCopyCounts() throws {
        var signals = CopySignals()
        let now = Date()
        signals.start()
        let test = try XCTUnwrap(signals.signal(test: true, now: now))
        XCTAssertTrue(test.isTest)
        XCTAssertEqual(signals.count, 0)
        XCTAssertEqual(signals.claim(now: now)?.id, test.id)
        let copy = try XCTUnwrap(signals.signal(now: now))
        XCTAssertFalse(copy.isTest)
        XCTAssertNil(signals.signal(test: true, now: now))
        XCTAssertEqual(signals.count, 1)
    }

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
