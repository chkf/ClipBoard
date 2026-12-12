import SwiftUI
import UIKit

enum KeyboardEntryPhase: Equatable {
    case preparing, loadingCategory, history, unavailable
}

@MainActor
final class ClipboardSession: ObservableObject {
    @Published private(set) var rows: [ClipRow] = []
    @Published private(set) var settings = HistorySettings()
    @Published private(set) var loaded = false
    @Published private(set) var entryPhase = KeyboardEntryPhase.preparing
    @Published private(set) var copied = 0
    @Published private(set) var message: String?
    @Published private(set) var captureError: String?
    @Published private(set) var fullAccess = false
    @Published private(set) var categories: [ClipCategory] = [.all]
    @Published private(set) var category = ClipCategory.all.id
    @Published private(set) var undoAvailable = false
    @Published private(set) var ordinaryCount = 0
    // Never carry text, categories or access rights through backgrounding.
    // The non-sensitive empty label can remain while UIKit hands off its snapshot.
    @Published private var retainingEmptyNotice = false
    private(set) var store: HistoryStore?
    private let keyboardAccess: (() -> Bool)?
    private let pasteboardProviders: @MainActor () -> [NSItemProvider]
    // iOS may keep more than one input controller alive for the same keyboard.
    // Hold weak references only. No preview data is shared between controllers.
    private static let previews = NSHashTable<ClipboardSession>.weakObjects()
    private let openingPage: (() throws -> HistoryStore.OpeningPage)?
    var layoutAfterInvalidation: (() -> Void)?
    private let open: (Bool) async throws -> HistoryStore
    private var monitor: Task<Void, Never>?
    private var firstRead: Task<Void, Never>?
    private var undoCleanup: Task<Void, Never>?
    private var capture: Task<Void, Never>?
    private var captureStamp: PasteStamp?
    private var notification: NSObjectProtocol?
    private var generation = UUID()
    private var listGeneration = UUID()
    private var failedStamp: PasteStamp?
    private var failedAttempts = 0
    private var retryAfter = Date.distantPast
    private var verifiedStamp: PasteStamp?
    private var revision = -1
    private var pageEnd = false
    private var paging = false
    private var lastPrune = Date.distantPast
    private let receiver = CaptureMirror.Reader()
    private var transfer: Task<Void, Never>?
    private var lastCheck = Date.distantPast
    private var keyboardOnScreen = false
    private var captureEnabled = true
    private var pendingEdit: Task<Void, Never>?
    var active = true

    init(keyboardAccess: (() -> Bool)? = nil,
         openingPage: (() throws -> HistoryStore.OpeningPage)? = nil,
         pasteboardProviders: @escaping @MainActor () -> [NSItemProvider] = { UIPasteboard.general.itemProviders },
         open: @escaping (Bool) async throws -> HistoryStore = { try await HistoryStore.shared(readOnly: $0) }) {
        self.keyboardAccess = keyboardAccess
        self.openingPage = openingPage
        self.pasteboardProviders = pasteboardProviders
        self.open = open
        if openingPage != nil { Self.previews.add(self) }
    }

    // OpeningPage already tells us what's stored. A pasteboard probe can add a
    // record later, but must not hide a confirmed empty page during a handoff.
    var emptyHistoryNotice: String? {
        guard rows.isEmpty else { return nil }
        if retainingEmptyNotice, entryPhase == .preparing { return "暂无历史记录" }
        if let problem = message ?? captureError { return problem }
        if !fullAccess, entryPhase == .history || entryPhase == .unavailable {
            return "打开「允许完全访问」可记录新内容。"
        }
        return entryPhase == .history ? "暂无历史记录" : nil
    }

    // The system may snapshot the initial hosting view before viewWillAppear.
    // Supply its real, read-only page before constructing the SwiftUI hierarchy.
    // No pasteboard, writes, transfer task or periodic timer until start().
    func preparePreview(fullAccess: Bool) {
        guard monitor == nil, entryPhase == .preparing else { return }
        guard let openingPage, let page = try? openingPage() else { return }
        self.fullAccess = fullAccess
        showOpeningPage(page)
    }

    private func showOpeningPage(_ page: HistoryStore.OpeningPage) {
        settings = page.settings
        categories = page.categories
        rows = page.rows
        category = ClipCategory.all.id
        ordinaryCount = 0
        lastPrune = .distantPast
        entryPhase = .history
    }

    func start(fullAccess: Bool, captureEnabled: Bool = true) {
        let resuming = !active
        if monitor != nil, fullAccess == self.fullAccess, captureEnabled == self.captureEnabled {
            active = true
            if resuming { verifiedStamp = nil }
            return
        }
        let reuse = entryPhase == .history && category == ClipCategory.all.id &&
            self.fullAccess == fullAccess && self.captureEnabled == captureEnabled
        suspendForSwitch()
        if reuse {
            // An inactive controller can hold a pre-clear page while another
            // one has already committed the clear. Refresh it before layout.
            if !rows.isEmpty, let openingPage, let page = try? openingPage(), page.rows != Array(rows.prefix(12)) {
                showOpeningPage(page)
            }
            let cutoff = settings.cutoff(at: Date())
            let retained = rows.prefix(60).filter { $0.isRetained(after: cutoff) }
            if rows != retained { rows = retained }
        } else if let openingPage, let page = try? openingPage() {
            showOpeningPage(page)
        } else {
            clearPresentation()
        }
        active = true
        self.fullAccess = fullAccess
        self.captureEnabled = captureEnabled
        if retainingEmptyNotice { retainingEmptyNotice = false }
        loaded = false
        undoAvailable = false
        message = nil
        let generation = self.generation
        if captureEnabled {
            notification = NotificationCenter.default.addObserver(forName: UIPasteboard.changedNotification,
                                                               object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == generation else { return }
                    // The provider may become readable after a paste prompt while UIKit
                    // still exposes the same (batched) counter to the extension.
                    self.verifiedStamp = nil
                    self.resetCaptureFailure()
                    await self.tick(generation)
                }
            }
        }
        let initial = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.tick(generation)
                // A visible preview can receive a tap while the writer is busy.
                // Keep that tap attached to this appearance's first usable read.
                guard self.generation == generation, self.active, !self.loaded, self.entryPhase == .history else { return }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
        firstRead = initial
        monitor = Task { [weak self] in
            await initial.value
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                await self?.tick(generation)
            }
        }
    }

    // UIKit may still be compositing the outgoing keyboard. End the session now
    // and leave its last presentation intact until the next host is known.
    func suspendForSwitch() {
        active = false
        monitor?.cancel()
        firstRead?.cancel()
        transfer?.cancel()
        transfer = nil
        lastCheck = .distantPast
        capture?.cancel()
        if let notification { NotificationCenter.default.removeObserver(notification) }
        notification = nil
        monitor = nil
        firstRead = nil
        capture = nil
        captureStamp = nil
        generation = UUID()
        resetCaptureFailure()
        verifiedStamp = nil
        revision = -1
        let edit = pendingEdit
        edit?.cancel()
        pendingEdit = nil
        if let store {
            undoCleanup = Task { await edit?.value; try? await store.discardUndo() }
        }
        listGeneration = UUID()
        store = nil
        paging = false
        pageEnd = false
    }

    func stop(keepingEmptyNotice: Bool = false) {
        let keep = keepingEmptyNotice && category == ClipCategory.all.id &&
            emptyHistoryNotice == "暂无历史记录"
        if keep != retainingEmptyNotice { retainingEmptyNotice = keep }
        suspendForSwitch()
        clearPresentation()
        fullAccess = false
    }

    func finishDisappearance() {
        guard !active else { return }
        if category != ClipCategory.all.id || entryPhase != .history {
            clearPresentation()
        } else if rows.count > 60 {
            rows = Array(rows.prefix(60))
        }
    }

    private func clearPresentation() {
        entryPhase = .preparing
        category = ClipCategory.all.id
        categories = [.all]
        undoAvailable = false
        ordinaryCount = 0
        lastPrune = .distantPast
        loaded = false
        rows = []
        message = nil
    }

    private func resetCaptureFailure() {
        failedStamp = nil
        failedAttempts = 0
        if captureError != nil { captureError = nil }
    }

    func keyboardVisibilityChanged(_ visible: Bool) {
        keyboardOnScreen = visible
        if visible { receiveIfVisible() }
    }

    // Reading the named board crosses a process boundary. Keep it out of
    // viewWillAppear and the initial layout of the remote keyboard.
    private func receiveIfVisible() {
        guard keyboardOnScreen, active, fullAccess, captureEnabled, let store, transfer == nil,
              Date().timeIntervalSince(lastCheck) >= 0.8 else { return }
        let cycle = generation
        lastCheck = Date()
        transfer = Task { [weak self] in
            await Task.yield()
            guard let self, self.generation == cycle else { return }
            defer { if self.generation == cycle { self.transfer = nil } }
            guard self.keyboardOnScreen, self.active, self.keyboardAccess?() == true else { return }
            do {
                guard try await self.receiver.receive(into: store) else { return }
                guard !Task.isCancelled, self.generation == cycle, self.active else { return }
                try await self.refresh(store, cycle: cycle)
            } catch { /* Unacknowledged items stay in the app for manual transfer. */ }
        }
    }

    private func tick(_ cycle: UUID) async {
        await undoCleanup?.value
        guard generation == cycle, active else { return }
        if let current = keyboardAccess?(), current != fullAccess {
            start(fullAccess: current, captureEnabled: captureEnabled)
            return
        }
        do {
            if store == nil {
                let connection = try await open(!fullAccess)
                guard generation == cycle else { return }
                // A pasteboard notification can finish opening the session while the timer is awaiting I/O.
                if store == nil { store = connection }
            }
            guard let store else { return }
            if fullAccess, Date().timeIntervalSince(lastPrune) >= 60 {
                try await store.prune()
                guard generation == cycle else { return }
                lastPrune = Date()
            }
            let state = try await refresh(store, cycle: cycle)
            guard generation == cycle, active, fullAccess, captureEnabled else { return }
            receiveIfVisible()
            let stamp = SystemPasteboard.stamp
            if failedStamp != nil, failedStamp != stamp { resetCaptureFailure() }
            if captureStamp == stamp { return }
            capture?.cancel()
            capture = nil
            captureStamp = nil
            // On first appearance verify the content as well as the counter. UIKit may
            // publish a batched counter update at the end of a foreground event loop.
            guard state.event?.stamp != stamp || verifiedStamp != stamp else { return }
            guard SystemPasteboard.hasCaptureContent else {
                resetCaptureFailure()
                return
            }
            if failedStamp == stamp, failedAttempts >= 3 || Date() < retryAfter { return }
            captureStamp = stamp
            capture = Task { [weak self] in
                guard let self else { return }
                defer {
                    if self.generation == cycle, self.captureStamp == stamp {
                        self.capture = nil
                        self.captureStamp = nil
                    }
                }
                do {
                    let clip = try await SystemPasteboard.read(self.pasteboardProviders())
                    try Task.checkCancellation()
                    // A paste prompt may temporarily deactivate the host while an authorized
                    // provider finishes. Entering the background invalidates the generation.
                    guard self.generation == cycle, self.fullAccess, self.keyboardAccess?() != false, SystemPasteboard.stamp == stamp else { return }
                    // UIKit can expose an empty provider or type list before the same copy becomes readable.
                    guard let clip else { self.resetCaptureFailure(); return }
                    try await store.observe(clip, stamp: stamp, replacing: state.event)
                    guard self.generation == cycle else { return }
                    self.resetCaptureFailure()
                    let committed = try await self.refresh(store, cycle: cycle)
                    if self.generation == cycle, committed.event == PasteEvent(stamp: stamp, key: clip.key) {
                        self.verifiedStamp = stamp
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard self.generation == cycle, !Task.isCancelled, SystemPasteboard.stamp == stamp else { return }
                    if case HistoryError.unreadable = error {
                        guard SystemPasteboard.hasCaptureContent else { self.resetCaptureFailure(); return }
                        self.failedAttempts = self.failedStamp == stamp ? self.failedAttempts + 1 : 1
                        self.failedStamp = stamp
                        self.retryAfter = Date().addingTimeInterval(Double(self.failedAttempts))
                        self.captureError = error.localizedDescription
                    } else {
                        self.message = error.localizedDescription
                    }
                }
            }
        } catch {
            guard generation == cycle, active else { return }
            if entryPhase == .history, let error = error as? HistoryError, error.isContention { return }
            if !loaded {
                clearPresentation()
                entryPhase = .unavailable
            }
            if fullAccess { message = error.localizedDescription }
        }
    }

    @discardableResult
    private func refresh(_ store: HistoryStore, cycle: UUID) async throws -> HistoryState {
        let list = listGeneration
        let limit = max(60, rows.count)
        let now = Date()
        // Time alone can age a row out of a read-only keyboard without a database revision.
        let cutoff = settings.cutoff(at: now)
        let expired = category == ClipCategory.all.id && rows.contains { !$0.isRetained(after: cutoff) }
        let (state, page) = try await store.categoryPage(since: expired ? -1 : revision, category: category, limit: limit, now: now)
        guard generation == cycle, list == listGeneration, let page,
              state.revision > revision || (expired && state.revision == revision) else { return state }
        pageEnd = page.rows.count < limit
        revision = state.revision
        var update = Transaction()
        update.disablesAnimations = true
        withTransaction(update) {
            if categories != page.categories { categories = page.categories }
            if category != page.selected { category = page.selected }
            if undoAvailable != page.canUndo { undoAvailable = page.canUndo }
            if ordinaryCount != page.ordinaryCount { ordinaryCount = page.ordinaryCount }
            if settings != state.settings { settings = state.settings }
            if rows != page.rows { rows = page.rows }
            if entryPhase == .unavailable { message = nil }
            if !loaded { loaded = true }
            if entryPhase != .history { entryPhase = .history }
        }
        return state
    }

    // A tap on a retained preview waits for the new session's connection. Read
    // bodies from that connection, and abandon the tap if the keyboard changes.
    private func readyStore(_ cycle: UUID) async -> HistoryStore? {
        guard generation == cycle, active else { return nil }
        if !loaded { await firstRead?.value }
        guard generation == cycle, active else { return nil }
        return store
    }

    func thumbnail(_ id: String) async -> Data? {
        let cycle = generation
        guard let store = await readyStore(cycle) else { return nil }
        let data = try? await store.thumbnail(id)
        return generation == cycle && active ? data : nil
    }

    func selectCategory(_ id: String) {
        guard category != id else { return }
        listGeneration = UUID()
        category = id
        rows = []
        entryPhase = .loadingCategory
        paging = false
        pageEnd = false
        revision = -1
        loaded = false
        let cycle = generation
        Task {
            guard let store = await readyStore(cycle) else { return }
            do { _ = try await refresh(store, cycle: cycle) }
            catch { if generation == cycle { message = error.localizedDescription } }
        }
    }

    func nextPage(after row: ClipRow) async {
        guard row.id == rows.last?.id, !pageEnd, !paging else { return }
        let cycle = generation, list = listGeneration
        guard let store = await readyStore(cycle), list == listGeneration,
              row.id == rows.last?.id, !pageEnd, !paging else { return }
        let startingRevision = revision
        paging = true
        defer { if generation == cycle, list == listGeneration { paging = false } }
        do {
            let page = try await store.page(after: row, category: category, ordinaryCutoff: settings.cutoff(at: Date()))
            guard generation == cycle, list == listGeneration, revision == startingRevision, rows.last?.id == row.id else { return }
            rows.append(contentsOf: page)
            pageEnd = page.count < 60
        } catch { if generation == cycle { message = error.localizedDescription } }
    }

    @discardableResult
    func copy(_ row: ClipRow) async -> Bool {
        let cycle = generation
        guard fullAccess, keyboardAccess?() != false, let store = await readyStore(cycle),
              keyboardAccess?() != false else { return false }
        do {
            try await store.copy(row.id) { try SystemPasteboard.write($0) }
            guard generation == cycle else { return false }
            message = nil
            copied += 1
            try await refresh(store, cycle: cycle)
            return true
        } catch { if generation == cycle { message = error.localizedDescription }; return false }
    }

    func selectInKeyboard(_ row: ClipRow, insert: (String) -> Void, advance: () -> Void) async {
        if row.isImage {
            if await copy(row) { UIAccessibility.post(notification: .announcement, argument: "图片已复制") }
            return
        }
        let cycle = generation
        guard let store = await readyStore(cycle) else { return }
        do {
            let body = try await store.body(row.id)
            let state = try await store.state()
            guard generation == cycle, active, let text = body.text else { return }
            insert(text)
            if state.settings.autoSwitch { advance() }
        } catch { if generation == cycle { message = error.localizedDescription } }
    }

    func edit(_ change: (HistoryStore) async throws -> Void) async {
        guard fullAccess, keyboardAccess?() != false, let store else { return }
        let cycle = generation
        do {
            try await change(store)
            try await refresh(store, cycle: cycle)
        } catch { if generation == cycle { message = error.localizedDescription } }
    }

    // Enqueue taps in delivery order (including Undo). A hidden keyboard abandons queued work.
    func enqueue(_ change: @escaping (HistoryStore) async throws -> Void) {
        guard active, fullAccess, keyboardAccess?() != false else { return }
        let cycle = generation
        let previous = pendingEdit
        pendingEdit = Task {
            await previous?.value
            guard !Task.isCancelled, let store = await readyStore(cycle), !Task.isCancelled,
                  keyboardAccess?() != false else { return }
            do {
                try await change(store)
                guard generation == cycle else { return }
                message = nil
                try await refresh(store, cycle: cycle)
            } catch { if generation == cycle { message = error.localizedDescription } }
        }
    }

    private func invalidateDormantPage() {
        guard !keyboardOnScreen, monitor == nil, entryPhase == .history, !rows.isEmpty else { return }
        // A hidden page cannot keep showing a row which was removed by another
        // controller. Re-read this controller's own data or discard the page
        // if protected files are busy. Never start capture from here.
        if fullAccess, keyboardAccess?() != false, let openingPage, let page = try? openingPage() {
            showOpeningPage(page)
        } else {
            clearPresentation()
        }
        layoutAfterInvalidation?()
    }

    func perform(_ action: HistoryAction) {
        enqueue { [weak self] store in
            try await store.organize(action)
            switch action {
            case .remove, .clearOrdinary:
                for preview in Self.previews.allObjects where preview !== self {
                    preview.invalidateDormantPage()
                }
            case .pin, .move: break
            }
        }
    }
    func undo() { enqueue { try await $0.undoOrganization() } }
    func report(_ error: Error) { message = error.localizedDescription }

}
