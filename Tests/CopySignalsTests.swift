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

    func testOnlyLatestEmptyCopyRetriesOnceWithOriginalIdentity() throws {
        var signals = CopySignals()
        signals.start()
        let t = Date()
        let a = try XCTUnwrap(signals.signal(now: t))
        XCTAssertEqual(signals.claim(now: t)?.id, a.id)
        XCTAssertNil(signals.retry(a, now: t))
        let t2 = t.addingTimeInterval(5)
        let b = try XCTUnwrap(signals.signal(now: t2))
        XCTAssertEqual(signals.claim(now: t2, empty: true)?.id, b.id)
        let t3 = t2.addingTimeInterval(0.6)
        let retry = try XCTUnwrap(signals.retry(b, now: t3))
        XCTAssertEqual(retry.id, b.id)
        XCTAssertEqual(retry.date, b.date)
        XCTAssertNotEqual(retry.notificationID, b.notificationID)
        XCTAssertTrue(retry.isRetry)
        XCTAssertEqual(signals.count, 2)
        XCTAssertEqual(signals.claim(now: t3, empty: true)?.id, b.id)
        XCTAssertNil(signals.retry(retry, now: t3))
        XCTAssertNil(signals.retry(b, now: t3))
        XCTAssertNil(signals.claim(now: t3))
    }

    func testNewCopyCancelsDelayedOrQueuedRetry() throws {
        let t = Date()
        let later = t.addingTimeInterval(1)
        for alreadyPosted in [false, true] {
            var signals = CopySignals()
            signals.start()
            let a = try XCTUnwrap(signals.signal(now: t))
            XCTAssertEqual(signals.claim(now: t, empty: true)?.id, a.id)
            if alreadyPosted { XCTAssertNotNil(signals.retry(a, now: t.addingTimeInterval(0.6))) }
            let b = try XCTUnwrap(signals.signal(now: later))
            XCTAssertNil(signals.pendingRetry)
            XCTAssertNil(signals.retry(a, now: later))
            XCTAssertEqual(signals.claim(now: later)?.id, b.id)
            XCTAssertNil(signals.claim(now: later))
            XCTAssertNil(signals.retry(a, now: later))
        }
    }

    func testScheduledProbeDefersToRealRetryUntilOriginalDeadline() throws {
        var signals = CopySignals()
        signals.start()
        let t = Date()
        let item = try XCTUnwrap(signals.signal(now: t))
        XCTAssertNotNil(signals.claim(now: t, empty: true))
        XCTAssertNil(signals.signal(test: true, now: t.addingTimeInterval(0.3)))
        let later = t.addingTimeInterval(0.6)
        XCTAssertNotNil(signals.retry(item, now: later))
        XCTAssertNil(signals.signal(test: true, now: later))
        XCTAssertEqual(signals.claim(now: later)?.id, item.id)
        XCTAssertNotNil(signals.signal(test: true, now: later))
        signals.start()
        XCTAssertNotNil(signals.signal(now: t))
        XCTAssertNotNil(signals.claim(now: t, empty: true))
        XCTAssertNotNil(signals.signal(test: true, now: t.addingTimeInterval(31)))
    }

    func testProbeAndSupersededEmptyReadCannotRetry() throws {
        var signals = CopySignals()
        signals.start()
        let t = Date()
        let probe = try XCTUnwrap(signals.signal(test: true, now: t))
        XCTAssertEqual(signals.claim(now: t, empty: true)?.id, probe.id)
        XCTAssertNil(signals.retry(probe, now: t))
        let a = try XCTUnwrap(signals.signal(now: t))
        let later = t.addingTimeInterval(1)
        let b = try XCTUnwrap(signals.signal(now: later))
        XCTAssertEqual(signals.claim(now: later, empty: true)?.id, a.id)
        XCTAssertNil(signals.retry(a, now: later))
        XCTAssertEqual(signals.claim(now: later)?.id, b.id)
        XCTAssertNil(signals.retry(a, now: later))
    }

    func testStopAndOriginalDeadlineBoundRetry() throws {
        let t = Date()
        var signals = CopySignals()
        signals.start()
        let item = try XCTUnwrap(signals.signal(now: t))
        XCTAssertNotNil(signals.claim(now: t, empty: true))
        signals.stop()
        XCTAssertNil(signals.retry(item, now: t))
        signals.start()
        XCTAssertNil(signals.retry(item, now: t))
        let next = try XCTUnwrap(signals.signal(now: t))
        XCTAssertNotNil(signals.claim(now: t, empty: true))
        XCTAssertNil(signals.retry(next, now: t.addingTimeInterval(31)))
        signals.start()
        let slow = try XCTUnwrap(signals.signal(now: t))
        XCTAssertNotNil(signals.claim(now: t.addingTimeInterval(29), empty: true))
        XCTAssertNotNil(signals.retry(slow, now: t.addingTimeInterval(29.6)))
        XCTAssertNil(signals.claim(now: t.addingTimeInterval(30.1)))
    }

    func testPartialSaveExplainsEmptyReturnUntilRecovered() throws {
        var progress = MonitorProgress()
        progress.submitted = 2
        progress.returned = 2
        progress.empty = 1
        XCTAssertTrue(try XCTUnwrap(progress.hint(events: 2, saved: 1)).contains("空回传"))
        progress.retried = 1
        progress.submitted += 1
        progress.returned += 1
        progress.recovered = 1
        XCTAssertNil(progress.hint(events: 2, saved: 2))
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
