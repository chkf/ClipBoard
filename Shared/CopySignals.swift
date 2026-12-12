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
