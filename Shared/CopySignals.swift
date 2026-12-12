import Foundation

// Only timestamps and identifiers cross the detector/automation boundary.
// The clipboard is sampled by the user's shortcut, not by the detector.
struct CopySignals {
    struct Event {
        let id = UUID()
        let date: Date
        let isTest: Bool
        var notificationID: String { "Clipboard.change." + id.uuidString }
    }
    private(set) var active = false
    private(set) var count = 0
    private var pending: [Event] = []
    private var last: Date?

    mutating func start() {
        self = Self()
        active = true
    }

    mutating func stop() {
        active = false
        pending.removeAll()
    }

    mutating func signal(test: Bool = false, now: Date = Date()) -> Event? {
        guard active else { return nil }
        pending.removeAll { now.timeIntervalSince($0.date) > 30 }
        if test {
            guard pending.isEmpty else { return nil }
        } else {
            if let last, now.timeIntervalSince(last) < 0.12 { return nil }
            last = now
            count += 1
        }
        let event = Event(date: now, isTest: test)
        pending.append(event)
        return event
    }

    mutating func discard(_ id: UUID) {
        pending.removeAll { $0.id == id }
    }

    mutating func claim(now: Date = Date()) -> Event? {
        guard active else { return nil }
        pending.removeAll { !(0...30).contains(now.timeIntervalSince($0.date)) }
        guard !pending.isEmpty else { return nil }
        return pending.removeFirst()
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
    var duplicates = 0
    var expired = 0

    func hint(events: Int, saved: Int) -> String? {
        guard events > 0 else { return nil }
        if returned == 0 && submitted > 0 {
            return "已提交通知，尚无快捷指令回传。请打开「通知」自动化，在「获取剪贴板」下方添加「保存剪贴板文本」。键盘打开时也会读取最后一次复制。"
        }
        if skipped + empty > 0 && saved == 0 {
            return "快捷指令未传回有效文本。请检查「保存剪贴板文本」的输入是否为「获取剪贴板」的结果。"
        }
        if duplicates > 0 {
            return "多次回传了相同文本。快捷指令读取执行时的剪贴板，已覆盖的内容无法恢复。"
        }
        if expired > 0 { return "部分通知在 30 秒内未收到回传，请检查自动化是否开启、两个动作是否完整。" }
        return nil
    }
}
