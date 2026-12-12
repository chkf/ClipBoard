import XCTest

final class OrganizationTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    private func capture(_ text: String, _ count: Int, into store: HistoryStore) async throws -> ClipRow {
        let previous = try await store.state().event
        try await store.observe(.text(text), stamp: .init(boot: 100,count: count), replacing: previous)
        let page = try await store.page()
        return try XCTUnwrap(page.first { $0.preview == text })
    }

    func testDelayedFirstTransferCannotRestoreADeletedKeyboardCopy() async throws {
        let store = try HistoryStore(directory: directory)
        let before = Date()
        let row = try await capture("later delivery", 1, into: store)
        try await store.organize(.remove(row.id))
        let delayed = CapturedItem(id: UUID(), date: before, clip: .text("later delivery"))
        try await store.importCapture(delayed)
        let empty = try await store.page()
        XCTAssertTrue(empty.isEmpty)
        let fresh = CapturedItem(id: UUID(), date: Date().addingTimeInterval(1), clip: delayed.clip)
        try await store.importCapture(fresh)
        let restored = try await store.page()
        XCTAssertEqual(restored.map(\.preview), ["later delivery"])
    }

    func testUndoMoveThenDeleteThenDismissKeyboard() async throws {
        let store = try HistoryStore(directory: directory)
        let row = try await capture("周三见",1,into: store)
        let group = try await store.saveCategory(name: "项目")
        try await store.organize(.move(row.id,to: group.id))
        try await store.organize(.remove(row.id))
        try await store.undoOrganization()
        let recovered = try await store.page(category: group.id)
        XCTAssertEqual(recovered.map(\.id), [row.id])
        XCTAssertEqual(recovered.first?.categoryID, group.id)
        try await store.undoOrganization()
        let ordinary = try await store.page(category: ClipCategory.unfiledID)
        XCTAssertEqual(ordinary,[row])
        try await store.organize(.move(row.id,to: group.id))
        let reopened = try HistoryStore(directory: directory)
        let reopenedDepth = try await reopened.undoDepth()
        let filed = try await reopened.page(category: group.id)
        XCTAssertEqual(reopenedDepth,0)
        XCTAssertEqual(filed, recovered)
        try await store.discardUndo()
        let clearedDepth = try await store.undoDepth()
        XCTAssertEqual(clearedDepth,0)
    }

    func testBulkClearProtectsFiledAndPinnedAndDoesNotDuplicateNewCopy() async throws {
        let store = try HistoryStore(directory: directory)
        let a = try await capture("A",1,into: store)
        let b = try await capture("B",2,into: store)
        let c = try await capture("C",3,into: store)
        let d = try await capture("D",4,into: store)
        try await store.organize(.move(a.id,to: "work"))
        try await store.organize(.pin(b.id,true))
        try await store.organize(.clearOrdinary)
        let left = try await store.page()
        XCTAssertEqual(Set(left.map(\.id)),[a.id,b.id])
        let newer = try await capture("C",5,into: store)
        XCTAssertNotEqual(c.id,newer.id)
        try await store.undoOrganization()
        let restored = try await store.page()
        XCTAssertEqual(Set(restored.map(\.id)),[a.id,b.id,d.id,newer.id])
        try await store.undoOrganization()
        let unpinned = try await store.page()
        XCTAssertFalse(unpinned.contains(where: \.isPinned))
        try await store.deleteCategory("work")
        let ordinary = try await store.page(category: "")
        XCTAssertEqual(ordinary.count,4)
    }

    func testRetryingCategoryChangesPreservesMembershipAndRejectsStaleDeletion() async throws {
        let store = try HistoryStore(directory: directory)
        let group = ClipCategory(id: UUID().uuidString, name: "草稿")
        let add = CategoryRequest(id: UUID(), operation: .add, category: group)
        try await store.applyCategory(add)
        try await store.applyCategory(add)
        let row = try await capture("周报", 1, into: store)
        try await store.organize(.move(row.id, to: group.id))
        let renamed = ClipCategory(id: group.id, name: "已确认")
        try await store.applyCategory(CategoryRequest(id: UUID(), operation: .rename, category: renamed))
        do {
            try await store.applyCategory(CategoryRequest(id: UUID(), operation: .remove, category: group))
            XCTFail("A pending deletion must still match the displayed category")
        } catch CategoryError.changed { }
        let filed = try await store.page(category: group.id)
        XCTAssertEqual(filed.map(\.id), [row.id])
        XCTAssertEqual(filed.first?.categoryID, group.id)
        let remove = CategoryRequest(id: UUID(), operation: .remove, category: renamed)
        try await store.applyCategory(remove)
        try await store.applyCategory(remove)
        let ordinary = try await store.page(category: ClipCategory.unfiledID)
        XCTAssertEqual(ordinary, [row])
    }

    func testAllIncludesFiledRecordsOnceAcrossPagesAndKeepsLegacyFolderDistinct() async throws {
        let store = try HistoryStore(directory: directory)
        // A pre-upgrade pending request can create a folder with the new system label.
        let custom = ClipCategory(id: UUID().uuidString, name: "全部")
        try await store.applyCategory(CategoryRequest(id: UUID(), operation: .add, category: custom))
        var ids = Set<String>()
        for count in 1...65 {
            let row = try await capture("条目 \(count)", count, into: store)
            ids.insert(row.id)
            if count.isMultiple(of: 2) { try await store.organize(.move(row.id, to: custom.id)) }
            if count == 1 { try await store.organize(.pin(row.id, true)) }
        }
        let reader = try HistoryStore(directory: directory, readOnly: true)
        let cutoff = HistorySettings().cutoff(at: Date())
        let first = try await reader.page(category: ClipCategory.all.id, ordinaryCutoff: cutoff)
        let second = try await reader.page(after: first.last, category: ClipCategory.all.id, ordinaryCutoff: cutoff)
        XCTAssertEqual(first.count, 60)
        XCTAssertEqual(second.count, 5)
        XCTAssertEqual(Set((first + second).map(\.id)), ids)
        XCTAssertTrue(first.first?.isPinned == true)
        let filed = try await reader.page(category: custom.id)
        XCTAssertEqual((first + second).filter { $0.categoryID == custom.id }, filed)
        let groups = try await reader.categories()
        XCTAssertEqual(groups.first, .all)
        XCTAssertEqual(groups.first?.displayName, "全部")
        XCTAssertEqual(groups.last?.displayName, "全部（自建）")
        let row = try XCTUnwrap(filed.first)
        do {
            try await store.organize(.move(row.id, to: ClipCategory.all.id))
            XCTFail("The aggregate tab cannot own a record")
        } catch CategoryError.changed {}
        try await store.organize(.move(row.id, to: ClipCategory.unfiledID))
        let refreshed = try await reader.page(category: ClipCategory.all.id, ordinaryCutoff: cutoff)
        XCTAssertNil(try XCTUnwrap(refreshed.first { $0.id == row.id }).categoryID)
    }
}
