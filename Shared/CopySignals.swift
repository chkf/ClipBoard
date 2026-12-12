import Foundation

// Only timestamps and identifiers cross the detector/automation boundary.
// The clipboard is sampled by the user's shortcut, not by the detector.
struct CopySignals {
    struct Event {
        let id: UUID
        let date: Date
        let isTest: Bool
        let isRetry: Bool
        var notificationID: String {
            "Clipboard.change." + id.uuidString + (isRetry ? ".retry" : "")
        }
    }
    private(set) var active = false
    private(set) var count = 0
    private var pending: [Event] = []
    private var last: Date?
    private var retryCandidate: Event?
    var pendingRetry: Event? { pending.first(where: { $0.isRetry }) }

    mutating func start() {
        self = Self()
        active = true
    }

    mutating func stop() {
        active = false
        retryCandidate = nil
        pending.removeAll()
    }

    mutating func signal(test: Bool = false, now: Date = Date()) -> Event? {
        guard active else { return nil }
        pending.removeAll { now.timeIntervalSince($0.date) > 30 }
        if test {
            // A scheduled diagnostic must not cancel a live copy while its
            // delayed retry is waiting to post.
            if let candidate = retryCandidate, (0...30).contains(now.timeIntervalSince(candidate.date)) {
                return nil
            }
            guard pending.isEmpty else { return nil }
        } else {
            if let last, now.timeIntervalSince(last) < 0.12 { return nil }
            last = now
            count += 1
        }
        // A fresh copy supersedes a previous empty read. A later read can
        // only see the current clipboard, never the superseded text.
        retryCandidate = nil
        pending.removeAll { $0.isRetry }
        let event = Event(id: UUID(), date: now, isTest: test, isRetry: false)
        pending.append(event)
        return event
    }

    mutating func discard(_ id: UUID) {
        if retryCandidate?.id == id { retryCandidate = nil }
        pending.removeAll { $0.id == id }
    }

    // Call once after an empty callback. Never extend the original lifetime
    // or synthesize a second history ID for this copy.
    mutating func retry(_ original: Event, now: Date = Date()) -> Event? {
        guard active, retryCandidate?.id == original.id, pending.isEmpty,
              !original.isTest, !original.isRetry,
              (0...30).contains(now.timeIntervalSince(original.date)) else { return nil }
        retryCandidate = nil
        let event = Event(id: original.id, date: original.date, isTest: false, isRetry: true)
        pending.append(event)
        return event
    }

    mutating func claim(now: Date = Date(), empty: Bool = false) -> Event? {
        guard active else { return nil }
        pending.removeAll { !(0...30).contains(now.timeIntervalSince($0.date)) }
        guard !pending.isEmpty else { return nil }
        let event = pending.removeFirst()
        retryCandidate = empty && pending.isEmpty && !event.isTest && !event.isRetry ? event : nil
        return event
    }
}


enum MonitorControl {
    case stop, manual, permission, start

    init(running: Bool, starting: Bool, manual: Bool, permitted: Bool) {
        if running || starting { self = .stop }
        else if manual { self = .manual }
        else if !permitted { self = .permission }
        else { self = .start }
    }
}

// Session-only counters. No clipboard values, location data or identifiers here.
struct MonitorProgress {
    var submitted = 0
    var returned = 0
    var skipped = 0
    var empty = 0
    var retried = 0
    var recovered = 0
    var ignored = 0
    var duplicates = 0
    var expired = 0

    func hint(events: Int, saved: Int) -> String? {
        guard events > 0 else { return nil }
        if returned == 0 && submitted > 0 {
            return "已提交通知，尚无快捷指令回传。请打开「通知」自动化，在「获取剪贴板」下方添加「保存剪贴板文本」。键盘打开时也会读取最后一次复制。"
        }
        if empty > recovered {
            return "快捷指令有空回传。请稍候查看「重试补存」。仍缺记录时，确认文本参数选了「获取剪贴板」的结果，或在获取前加「等待 1 秒」再试。"
        }
        if skipped > 0 && saved == 0 {
            return "快捷指令未传回有效文本。请检查「保存剪贴板文本」的输入是否为「获取剪贴板」的结果。"
        }
        if duplicates > 0 {
            return "多次回传了相同文本。快捷指令读取执行时的剪贴板，已覆盖的内容无法恢复。"
        }
        if expired > 0 { return "部分通知在 30 秒内未收到回传，请检查自动化是否开启、两个动作是否完整。" }
        return nil
    }
}
