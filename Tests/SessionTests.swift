import Combine
import SQLite3
import UIKit
import XCTest

@MainActor
final class SessionTests: XCTestCase {
    private func eventually(file: StaticString = #filePath, line: UInt = #line,
                            _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(12)
        while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(predicate(), file: file, line: line)
    }

    func testSwitchKeepsAllPreviewAndFirstTapWhileNewConnectionOpens() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let seed = try HistoryStore(directory: directory)
        try await seed.observe(.text("第一条"), stamp: .init(boot: 1, count: 1), replacing: nil)
        var hold: AsyncStream<Void>?
        let session = ClipboardSession(open: { readOnly in
            if let hold { for await _ in hold {} }
            return try HistoryStore(directory: directory, readOnly: readOnly)
        })
        defer { session.stop(); try? FileManager.default.removeItem(at: directory) }
        session.start(fullAccess: true, captureEnabled: false)
        try await eventually { session.loaded }
        let row = try XCTUnwrap(session.rows.first)
        session.perform(.pin(row.id, true))
        try await eventually { session.undoAvailable && session.rows.first?.isPinned == true }
        let displayed = session.rows, categories = session.categories
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        hold = gate.stream

        session.suspendForSwitch()
        XCTAssertEqual(session.rows, displayed)
        XCTAssertNil(session.store)
        session.finishDisappearance()
        session.start(fullAccess: true, captureEnabled: false)
        XCTAssertFalse(session.loaded)
        XCTAssertEqual(session.entryPhase, .history)
        XCTAssertEqual(session.rows, displayed)
        XCTAssertEqual(session.categories, categories)
        XCTAssertFalse(session.undoAvailable)
        var text = ""
        let tap = Task { await session.selectInKeyboard(row, insert: { text += $0 }, advance: { XCTFail() }) }
        await Task.yield()
        gate.continuation.finish()
        await tap.value
        XCTAssertEqual(text, "第一条")
        XCTAssertFalse(session.undoAvailable)

        let secondGate = AsyncStream<Void>.makeStream()
        defer { secondGate.continuation.finish() }
        hold = secondGate.stream
        session.suspendForSwitch()
        session.start(fullAccess: true, captureEnabled: false)
        let abandoned = Task { await session.selectInKeyboard(row, insert: { _ in XCTFail("Inserted after dismissal") }, advance: { XCTFail() }) }
        await Task.yield()
        session.stop()
        secondGate.continuation.finish()
        await abandoned.value
        XCTAssertTrue(session.rows.isEmpty)
    }

    func testEmptyPageStaysVisibleAcrossSwitchAndControllerReplacement() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try HistoryStore(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        UIPasteboard.general.items = []
        try await eventually { !SystemPasteboard.hasCaptureContent }

        for _ in 0..<2 {
            let gate = AsyncStream<Void>.makeStream()
            let session = ClipboardSession(openingPage: { try HistoryStore.openingPage(in: directory) },
                                           open: { _ in
                for await _ in gate.stream {}
                return store
            })
            defer { gate.continuation.finish(); session.stop() }
            XCTAssertNil(session.emptyHistoryNotice, "An unknown page is not empty")
            session.preparePreview(fullAccess: true)
            XCTAssertEqual(session.emptyHistoryNotice, "暂无历史记录")
            XCTAssertNil(session.store)
            XCTAssertFalse(session.loaded)
            session.start(fullAccess: true)
            XCTAssertEqual(session.emptyHistoryNotice, "暂无历史记录")
            XCTAssertFalse(session.loaded)
            gate.continuation.finish()
            try await eventually { session.loaded }
            session.suspendForSwitch()
            session.finishDisappearance()
            XCTAssertEqual(session.emptyHistoryNotice, "暂无历史记录")
            session.start(fullAccess: true)
            XCTAssertFalse(session.loaded)
            XCTAssertEqual(session.emptyHistoryNotice, "暂无历史记录")
            try await eventually { session.loaded }
            XCTAssertEqual(session.emptyHistoryNotice, "暂无历史记录")
            session.stop(keepingEmptyNotice: true)
            session.finishDisappearance()
            XCTAssertEqual(session.emptyHistoryNotice, "暂无历史记录")
            XCTAssertFalse(session.fullAccess)
            XCTAssertNil(session.store)
            session.start(fullAccess: true)
            XCTAssertEqual(session.emptyHistoryNotice, "暂无历史记录")
        }
    }

    func testClearingRowsInvalidatesHiddenControllerBeforeItReappears() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try HistoryStore(directory: directory)
        try await store.observe(.text("old first frame"), stamp: .init(boot: 1, count: 1), replacing: nil)
        let hidden = ClipboardSession(openingPage: { try HistoryStore.openingPage(in: directory) }, open: { _ in store })
        let active = ClipboardSession(openingPage: { try HistoryStore.openingPage(in: directory) }, open: { _ in store })
        defer { hidden.stop(); active.stop() }
        hidden.start(fullAccess: true, captureEnabled: false)
        try await eventually { hidden.loaded && hidden.rows.count == 1 }
        hidden.suspendForSwitch()
        hidden.finishDisappearance()
        var renders = 0
        hidden.layoutAfterInvalidation = { renders += 1 }
        active.start(fullAccess: true, captureEnabled: false)
        try await eventually { active.loaded }
        active.perform(.clearOrdinary)
        try await eventually { active.rows.isEmpty && renders == 1 }
        XCTAssertFalse(hidden.active)
        XCTAssertNil(hidden.store)
        XCTAssertEqual(hidden.emptyHistoryNotice, "暂无历史记录")
        XCTAssertTrue(hidden.rows.isEmpty)
    }

    func testDormantControllerDoesNotDisplayRowsClearedByAnotherController() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try HistoryStore(directory: directory)
        try await store.observe(.text("removed on a different controller"), stamp: .init(boot: 1, count: 1), replacing: nil)
        let session = ClipboardSession(openingPage: { try HistoryStore.openingPage(in: directory) }, open: { _ in store })
        defer { session.stop() }
        session.preparePreview(fullAccess: true)
        XCTAssertEqual(session.rows.count, 1)
        try await store.organize(.clearOrdinary)
        session.start(fullAccess: true)
        XCTAssertTrue(session.rows.isEmpty)
        XCTAssertEqual(session.emptyHistoryNotice, "暂无历史记录")
    }

    func testNewControllerShowsItsStoredFirstFrameThroughBusyAndDelayedReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try HistoryStore(directory: directory)
        let now = Date(), old = now.addingTimeInterval(-4 * 86_400)
        for (index, value) in ["过期", "归档", "置顶", "第一条", "第二条"].enumerated() {
            let previous = try await store.state().event
            try await store.observe(.text(value), stamp: .init(boot: 1, count: index + 1), replacing: previous,
                                    now: index < 3 ? old : now.addingTimeInterval(Double(index - 5)))
        }
        let all = try await store.page()
        let filed = try XCTUnwrap(all.first { $0.preview == "归档" })
        let pinned = try XCTUnwrap(all.first { $0.preview == "置顶" })
        try await store.organize(.move(filed.id, to: "work"))
        try await store.organize(.pin(pinned.id, true))
        // Put the old filed record beyond the twelve newest candidates on cold entry.
        for index in 6...20 {
            let previous = try await store.state().event
            try await store.observe(.text("过期 \(index)"), stamp: .init(boot: 1, count: index), replacing: previous,
                                    now: old.addingTimeInterval(Double(index)))
        }
        let expected = ["置顶", "第二条", "第一条", "归档"]
        let writerGate = AsyncStream<Void>.makeStream()
        var attempts = 0
        let session = ClipboardSession(openingPage: { try HistoryStore.openingPage(in: directory) }, open: { _ in
            attempts += 1
            if attempts == 1 { throw HistoryError.database(SQLITE_BUSY) }
            for await _ in writerGate.stream {}
            return store
        })
        defer { writerGate.continuation.finish(); session.stop(); try? FileManager.default.removeItem(at: directory) }

        session.preparePreview(fullAccess: true)
        XCTAssertEqual(session.rows.map(\.preview), expected)
        XCTAssertNil(session.store)
        session.start(fullAccess: true, captureEnabled: false)
        XCTAssertEqual(session.rows.map(\.preview), expected)
        XCTAssertNil(session.emptyHistoryNotice)
        XCTAssertEqual(session.categories.map(\.name), ["全部", "工作", "常用"])
        XCTAssertEqual(session.entryPhase, .history)
        XCTAssertFalse(session.loaded)
        var visiblePages = [[String]](), phases = [KeyboardEntryPhase]()
        let pages = session.$rows.sink { visiblePages.append($0.map(\.preview)) }
        let states = session.$entryPhase.sink { phases.append($0) }
        defer { pages.cancel(); states.cancel() }
        let first = try XCTUnwrap(session.rows.first)
        var inserts: [String] = []
        let tap = Task { await session.selectInKeyboard(first, insert: { inserts.append($0) }, advance: { XCTFail() }) }
        try await eventually { attempts == 2 }
        XCTAssertFalse(session.loaded)
        writerGate.continuation.finish()
        await tap.value
        XCTAssertEqual(inserts, ["置顶"])
        try await eventually { session.loaded }
        XCTAssertTrue(visiblePages.allSatisfy { $0 == expected })
        XCTAssertTrue(phases.allSatisfy { $0 == .history })
        session.suspendForSwitch()
        session.finishDisappearance()
        session.start(fullAccess: true, captureEnabled: false)
        XCTAssertEqual(session.rows.map(\.preview), expected)
        session.stop()
        XCTAssertTrue(session.rows.isEmpty)
        try await store.delete(pinned.id)
        session.start(fullAccess: true, captureEnabled: false)
        XCTAssertEqual(session.rows.map(\.preview), ["第二条", "第一条", "归档"])
    }

    func testSwitchDropsFiledOrRevokedPreviewAndWaitsForTheActualCategoryPage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let seed = try HistoryStore(directory: directory)
        try await seed.observe(.text("工作备忘"), stamp: .init(boot: 1, count: 1), replacing: nil)
        let page = try await seed.page()
        let row = try XCTUnwrap(page.first)
        try await seed.organize(.move(row.id, to: "work"))
        let gate = AsyncStream<Void>.makeStream()
        let session = ClipboardSession(open: { readOnly in
            if readOnly {
                for await _ in gate.stream {}
                throw HistoryError.sharedContainer
            }
            return try HistoryStore(directory: directory)
        })
        defer { gate.continuation.finish(); session.stop(); try? FileManager.default.removeItem(at: directory) }
        session.start(fullAccess: true, captureEnabled: false)
        try await eventually { session.loaded }
        session.selectCategory("work")
        try await eventually { session.loaded && session.rows.first?.categoryID == "work" }
        session.suspendForSwitch()
        XCTAssertEqual(session.rows.map(\.id), [row.id])
        session.finishDisappearance()
        XCTAssertTrue(session.rows.isEmpty)
        session.start(fullAccess: true, captureEnabled: false)
        try await eventually { session.loaded }
        XCTAssertEqual(session.category, ClipCategory.all.id)
        XCTAssertEqual(session.rows.map(\.id), [row.id])
        let previous = try await seed.state().event
        try await seed.observe(.text("新记录"), stamp: .init(boot: 1, count: 2), replacing: previous)
        try await eventually { session.rows.count == 2 }
        session.suspendForSwitch()
        session.start(fullAccess: false, captureEnabled: false)
        XCTAssertEqual(session.entryPhase, .preparing)
        XCTAssertTrue(session.rows.isEmpty)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(session.entryPhase, .preparing)
        XCTAssertFalse(session.loaded)
        XCTAssertNil(session.message)
        gate.continuation.finish()
        try await eventually { session.entryPhase == .unavailable }
        XCTAssertTrue(session.rows.isEmpty)
    }

    func testAutomaticCaptureReopenOwnWritesAndKeyboardReuse() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try HistoryStore(directory: directory)
        let session = ClipboardSession(open: { _ in store })
        defer { session.stop(); try? FileManager.default.removeItem(at: directory) }
        let text = "  line one\nline two\nline three\n"
        let board = UIPasteboard.general
        let before = board.changeCount
        board.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
        try await eventually { board.changeCount != before && board.string == text }
        session.start(fullAccess: true)
        try await eventually { session.rows.first?.preview == text }
        let initial = try XCTUnwrap(session.rows.first)
        session.stop()
        session.start(fullAccess: true)
        try await eventually { session.loaded }
        XCTAssertEqual(initial, session.rows.first)
        var inserted = "", switches = 0
        await session.selectInKeyboard(initial, insert: { inserted = $0 }, advance: { switches += 1 })
        XCTAssertEqual(inserted, text)
        XCTAssertEqual(switches, 0)
        let unchanged = try await store.page()
        XCTAssertEqual(unchanged.first, initial)
        try await store.autoSwitch(true)
        await session.selectInKeyboard(initial, insert: { inserted = $0 }, advance: { switches += 1 })
        XCTAssertEqual(switches, 1)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 32, height: 24)).image { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        }
        let png = try XCTUnwrap(image.pngData())
        UIPasteboard.general.setData(png, forPasteboardType: "public.png")
        try await eventually { session.rows.first?.isImage == true }
        let item = try XCTUnwrap(session.rows.first)
        UIPasteboard.general.string = "another copy"
        try await eventually { session.rows.first?.preview == "another copy" }
        await session.selectInKeyboard(item, insert: { _ in XCTFail("Image inserted as text") }, advance: { switches += 1 })
        XCTAssertEqual(UIPasteboard.general.data(forPasteboardType: "public.png"), png)
        XCTAssertEqual(switches, 1)
        let copied = try await store.page()
        XCTAssertEqual(copied.first?.id, item.id)
        XCTAssertGreaterThan(try XCTUnwrap(copied.first?.updated), item.updated)
        session.stop()
        session.start(fullAccess: true)
        try await eventually { session.loaded }
        XCTAssertEqual(session.rows, copied)
        await session.edit { try await $0.delete() }
        session.stop()
        session.start(fullAccess: true)
        try await eventually { session.loaded }
        XCTAssertTrue(session.rows.isEmpty)
        XCTAssertEqual(UIPasteboard.general.data(forPasteboardType: "public.png"), png)
        session.active = false
        UIPasteboard.general.string = "while inactive"
        try await Task.sleep(for: .milliseconds(1250))
        XCTAssertTrue(session.rows.isEmpty)
        session.start(fullAccess: true)
        try await eventually { session.rows.first?.preview == "while inactive" }
        let lastCopy = try await store.state().event
        UIPasteboard.general.items = []
        try await Task.sleep(for: .milliseconds(1250))
        let afterEmptyProbe = try await store.state().event
        XCTAssertEqual(afterEmptyProbe, lastCopy)
        XCTAssertNil(session.captureError)
        XCTAssertEqual(session.rows.first?.preview, "while inactive")
    }

    func testEmptyAndPendingPasteboardsClearReadErrorsWithoutConsumingTheCopy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try HistoryStore(directory: directory)
        let board = UIPasteboard.general
        board.items = []
        try await eventually { !SystemPasteboard.hasCaptureContent }
        let denied = NSItemProvider()
        denied.registerDataRepresentation(forTypeIdentifier: "public.utf8-plain-text", visibility: .all) { complete in
            complete(nil, CocoaError(.fileReadNoPermission))
            return nil
        }
        var providers = [denied], probes = 0
        let session = ClipboardSession(pasteboardProviders: { probes += 1; return providers }, open: { _ in store })
        defer { session.stop(); try? FileManager.default.removeItem(at: directory) }
        session.start(fullAccess: true)
        try await eventually { session.loaded && session.emptyHistoryNotice == "暂无历史记录" }
        XCTAssertTrue(session.rows.isEmpty)
        XCTAssertNil(session.message)
        XCTAssertNil(session.captureError)
        board.string = "待载入"
        try await eventually { session.captureError != nil }
        board.items = []
        try await eventually { !SystemPasteboard.hasCaptureContent && session.captureError == nil }
        providers = [NSItemProvider()]
        let before = probes
        board.string = "下一条"
        try await eventually { probes > before }
        let pendingStamp = SystemPasteboard.stamp
        let event = try await store.state().event
        XCTAssertNil(event)
        XCTAssertNil(session.captureError)
        providers = [NSItemProvider(object: "下一条" as NSString)]
        try await eventually { session.rows.map(\.preview) == ["下一条"] }
        XCTAssertNil(session.emptyHistoryNotice)
        let captured = try await store.state().event
        XCTAssertEqual(captured?.stamp, pendingStamp)
    }

    func testResumingRechecksTheContentsOfAnAlreadySeenPasteCount() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try HistoryStore(directory: directory)
        let session = ClipboardSession(open: { _ in store })
        defer { session.stop(); try? FileManager.default.removeItem(at: directory) }
        let text = "Current clipboard content"
        let board = UIPasteboard.general
        let before = board.changeCount
        board.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
        try await eventually { board.changeCount != before && board.string == text }
        session.start(fullAccess: true)
        try await eventually { session.rows.first?.preview == text }

        let state = try await store.state()
        let event = try XCTUnwrap(state.event)
        let earlier = "Earlier representation"
        try await store.observe(.text(earlier), stamp: event.stamp, replacing: event)
        try await eventually { session.rows.first?.preview == earlier }
        session.active = false
        session.start(fullAccess: true)
        try await eventually { session.rows.first?.preview == text }
        XCTAssertEqual(board.changeCount, event.stamp.count)
    }

    func testKeyboardWithoutFullAccessOnlyInsertsExistingText() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try HistoryStore(directory: directory)
        let text = "saved"
        try await store.observe(.text(text), stamp: PasteStamp(boot: 1, count: 1), replacing: nil)
        let reader = try HistoryStore(directory: directory, readOnly: true)
        var fullAccess = false
        let session = ClipboardSession(keyboardAccess: { fullAccess }, open: { readOnly in readOnly ? reader : store })
        defer { session.stop(); try? FileManager.default.removeItem(at: directory) }
        UIPasteboard.general.string = "must not capture"
        session.start(fullAccess: false)
        try await eventually { session.loaded }
        let row = try XCTUnwrap(session.rows.first)
        var inserted = ""
        await session.selectInKeyboard(row, insert: { inserted = $0 }, advance: { XCTFail() })
        XCTAssertEqual(inserted, text)
        let copied = await session.copy(row)
        XCTAssertFalse(copied)
        XCTAssertEqual(UIPasteboard.general.string, "must not capture")
        let rows = try await store.page()
        XCTAssertEqual(rows.map(\.preview), [text])
        fullAccess = true
        try await eventually { session.fullAccess && session.rows.first?.preview == "must not capture" }
        fullAccess = false
        try await eventually { !session.fullAccess && session.loaded }
        UIPasteboard.general.string = "after revocation"
        XCTAssertFalse(session.rows.contains { $0.preview == "after revocation" })
    }
}
