import AppIntents
import ActivityKit
import ObjectiveC
import CoreLocation
import SwiftUI
import UIKit
import UserNotifications

struct SaveClipboardText: AppIntent {
    static var title: LocalizedStringResource = "保存剪贴板文本"
    static var description = IntentDescription("把快捷指令传入的文本存入本机 Clipboard 历史。请先在 Clipboard 里开启监听或单独允许快捷指令。")
    static var openAppWhenRun = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "文本") var text: String?

    @MainActor func perform() async throws -> some IntentResult {
        try await CopyMonitor.shared.accept(text ?? "")
        return .result()
    }
}

struct SkipClipboardChange: AppIntent {
    static var title: LocalizedStringResource = "跳过此次复制"
    static var description = IntentDescription("在复制通知自动化中，遇到非文本或空值时结束本次等待，不保存任何内容。")
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        CopyMonitor.shared.skip()
        return .result()
    }
}

private enum MonitorError: LocalizedError {
    case inactive, empty, locked, unavailable
    var errorDescription: String? {
        switch self {
        case .inactive: "没有待处理的复制事件。请在 Clipboard 检查监听状态。"
        case .empty: "没有可保存的文本。"
        case .locked: "请先解锁设备。"
        case .unavailable: "本机未提供复制事件接口。仍可单独使用快捷指令。"
        }
    }
}

// Only the app target contains this experimental, undocumented event source.
// As in the public Clip monitor, it observes changes, never the payload.
@MainActor private final class CopyEventSource {
    private var observation: NSObjectProtocol?
    private var listening = false

    func start(_ handler: @escaping @MainActor () -> Void) throws {
        #if targetEnvironment(simulator)
        throw MonitorError.unavailable
        #else
        guard let connection = NSClassFromString("PBServerConnection") else { throw MonitorError.unavailable }
        let begin = NSSelectorFromString("beginListeningToPasteboardChangeNotifications")
        guard class_getClassMethod(connection, begin) != nil else { throw MonitorError.unavailable }
        if !listening {
            _ = (connection as AnyObject).perform(begin)
            listening = true
        }
        observation = NotificationCenter.default.addObserver(forName: Notification.Name("com.apple.pasteboard.changed"),
                                                              object: nil, queue: .main) { _ in
            Task { @MainActor in handler() }
        }
        #endif
    }

    func stop() {
        if let observation { NotificationCenter.default.removeObserver(observation) }
        observation = nil
        #if !targetEnvironment(simulator)
        let end = NSSelectorFromString("endListeningToPasteboardChangeNotifications")
        if listening, let connection = NSClassFromString("PBServerConnection"), class_getClassMethod(connection, end) != nil {
            _ = (connection as AnyObject).perform(end)
            listening = false
        }
        #endif
    }
}

@MainActor final class CopyMonitor: NSObject, ObservableObject, @MainActor CLLocationManagerDelegate {
    static let shared = CopyMonitor()
    static let trigger = "Clipboard 复制事件"
    private static let manualKey = "AllowShortcutOnly"
    private static let controlKey = "AllowStartingMonitorFromShortcuts"
    @Published var showSettings = false
    @Published private(set) var indicatorAvailable = false
    @Published var permitsControl = UserDefaults.standard.bool(forKey: controlKey) {
        didSet {
            UserDefaults.standard.set(permitsControl, forKey: Self.controlKey)
            if !permitsControl { disarmIdleControl() }
        }
    }
    var control: MonitorControl {
        MonitorControl(running: running, starting: starting, manual: manual, permitted: permitsControl)
    }
    var statusTitle: String {
        if starting { return "启动中" }
        if running {
            if detected > 0 && progress.returned == 0 { return "等待回传" }
            return saved > 0 ? "已保存 \(saved) 条" : "监听中"
        }
        return manual ? "仅快捷指令" : "未开启"
    }
    private let source = CopyEventSource()
    private var location: CLLocationManager?
    private var liveSession: MonitorLiveSession?
    private var endingActivity: Task<Void, Never>?
    private let notifications = UNUserNotificationCenter.current()
    private var run = UUID()
    private var signals = CopySignals()
    private var previousKey: String?
    private var previousDate = Date.distantPast
    private var issued = Set<String>()
    private var retryTask: Task<Void, Never>?
    @Published private(set) var starting = false
    @Published private(set) var running = false
    @Published private(set) var testResult: String?
    @Published private(set) var progress = MonitorProgress()
    @Published private(set) var paired = CaptureDelivery.hasDelivered
    @Published private(set) var detected = 0
    @Published private(set) var saved = 0
    @Published private(set) var pending = 0
    @Published private(set) var problem: String?
    @Published private(set) var manual = UserDefaults.standard.bool(forKey: manualKey)
    let local = (try? HistoryContainer.url()) == nil

    #if DEBUG && targetEnvironment(simulator)
    @Published var controlTrace = ""
    func recordControlState(_ reply: String) {
        guard ProcessInfo.processInfo.environment["CLIPBOARD_CONTROL_FIXTURE"] != nil else { return }
        let state = UIApplication.shared.applicationState == .background ? "background" : "foreground"
        controlTrace += state + "/" + reply + "|"
    }
    #endif

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(locked),
            name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(foreground),
            name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    func allowShortcuts(_ enabled: Bool) {
        guard !running, !starting else { return }
        manual = enabled
        if enabled { disarmIdleControl() }
        UserDefaults.standard.set(enabled, forKey: Self.manualKey)
        problem = nil
    }

    private func disarmIdleControl() {
        guard !running, !starting, MonitorLiveSession.holdsStandby else { return }
        MonitorLiveSession.releaseStandby()
        Task {
            guard !running, !starting, !MonitorLiveSession.holdsStandby else { return }
            await MonitorLiveSession.endOrphans()
            refreshIndicator()
        }
    }

    func refreshIndicator() {
        indicatorAvailable = MonitorLiveSession.hasIndicator || MonitorLiveSession.holdsStandby
    }

    func prepareControl() async {
        guard !starting, !running, UIApplication.shared.applicationState == .active else { return }
        problem = nil
        if MonitorLiveSession.hasIndicator || MonitorLiveSession.holdsStandby {
            await MonitorLiveSession.endOrphans()
        } else if permitsControl && !manual {
            switch CLLocationManager().authorizationStatus {
            case .authorizedAlways, .authorizedWhenInUse: break
            default: problem = "请先开启一次监听，允许使用 App 期间定位，再停止并准备后台开关。"; return
            }
            guard MonitorLiveSession.widgetInstalled else {
                problem = "重签时请保留实时活动扩展 ClipboardStatus。"
                return
            }
            guard MonitorLiveSession.allowed else {
                problem = "请在系统设置中允许 Clipboard 实时活动。"
                return
            }
            do {
                try MonitorLiveSession.prepare()
                for _ in 0..<20 {
                    if MonitorLiveSession.isPrepared { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
            } catch { problem = liveActivityError(error) }
        }
        refreshIndicator()
    }

    private func liveActivityError(_ error: Error) -> String {
        #if DEBUG && targetEnvironment(simulator)
        print("Simulator ActivityKit request failed: \(error)")
        #endif
        if let reason = error as? ActivityAuthorizationError, case .visibility = reason {
            return "系统拒绝在后台新建实时活动。请先在复制监听页点「准备后台开关」。"
        }
        return "无法启动实时活动。请检查权限和扩展，或在复制监听页点「准备后台开关」。"
    }

    // Background-only control. Never queue a deferred foreground start, ask for
    // user permissions, or navigate to a view from this path.
    func toggleFromShortcut() async -> String {
        if control == .stop {
            stop(keepReady: permitsControl)
            await endingActivity?.value
            refreshIndicator()
            return "复制监听已停止。"
        }
        // If iOS killed the host but left its visible indicator, the next
        // tap means stop. Do not restart monitoring behind an old indicator.
        if MonitorLiveSession.hasIndicator && !MonitorLiveSession.isPrepared {
            await MonitorLiveSession.endOrphans()
            refreshIndicator()
            return "上次监听已结束，已关闭实时活动。"
        }
        guard #available(iOS 27.0, *) else { return "后台复制监听需要 iOS 27。" }
        switch control {
        case .stop: return "监听状态已改变，请重试。"
        case .permission: return "请先在 Clipboard 允许快捷指令开启监听。"
        case .manual: return "请先关闭「单独允许快捷指令存入」。"
        case .start: break
        }

        let cycle = run
        problem = nil
        starting = true
        let message = await beginLiveSession(cycle: cycle)
        guard cycle == run else {
            let reason = problem ?? "已取消开启。"
            await endingActivity?.value
            return reason
        }
        if let message {
            stop(message)
            await endingActivity?.value
            return message
        }
        return "复制监听已开启。再次运行可停止。"
    }

    private func beginLiveSession(cycle: UUID) async -> String? {
        let settings = await notifications.notificationSettings()
        guard cycle == run, starting, permitsControl, !Task.isCancelled else { return "已取消开启。" }
        guard UIApplication.shared.isProtectedDataAvailable else { return "请先解锁设备。" }
        let skipEventSource: Bool
        #if DEBUG && targetEnvironment(simulator)
        skipEventSource = ProcessInfo.processInfo.environment["CLIPBOARD_CONTROL_FIXTURE"] == "location"
        #else
        skipEventSource = false
        #endif
        if !skipEventSource && settings.authorizationStatus != .authorized && settings.authorizationStatus != .provisional {
            return "请先在 Clipboard 开启一次监听，并允许发送通知。"
        }
        switch CLLocationManager().authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: break
        default: return "请先在 Clipboard 授权使用 App 期间定位。"
        }
        guard MonitorLiveSession.widgetInstalled else { return "缺少实时活动扩展，重签时请保留 ClipboardStatus。" }
        guard MonitorLiveSession.allowed else { return "请在系统设置中允许 Clipboard 实时活动。" }
        let session: MonitorLiveSession
        do { session = try MonitorLiveSession() }
        catch { return liveActivityError(error) }
        liveSession = session
        session.observe { [weak self] message in
            guard let self, self.run == cycle else { return }
            self.stop(message)
        }

        // Do not report success merely because Activity.request succeeded.
        let deadline = ContinuousClock.now + .seconds(5)
        while !session.ready || !session.visible {
            guard run == cycle, starting, permitsControl, !Task.isCancelled else { return "已取消开启。" }
            if ContinuousClock.now >= deadline {
                if !session.visible { return "实时活动尚未显示，未开启监听。" }
                return session.notInUse ? "系统不允许本次后台定位，未开启监听。" : "后台定位未能及时启动，未开启监听。"
            }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return "已取消开启。" }
        }
        guard run == cycle, starting, permitsControl, !Task.isCancelled,
              UIApplication.shared.isProtectedDataAvailable else { return "已取消开启。" }
        do {
            if !skipEventSource { try registerEvents(cycle: cycle) }
        } catch { return error.localizedDescription }
        // Newly registered events stay gated by running until the visible
        // activity is up to date. Stop or lock can race the ActivityKit await.
        await session.markRunning()
        guard run == cycle, starting, permitsControl, !Task.isCancelled, session.visible,
              UIApplication.shared.isProtectedDataAvailable else { return "已取消开启。" }
        beginCollection()
        return nil
    }

    func start() async {
        guard !starting, !running, !manual else { return }
        guard #available(iOS 27.0, *) else { problem = "通知自动化需要 iOS 27。"; return }
        if MonitorLiveSession.hasIndicator {
            await MonitorLiveSession.endOrphans()
            refreshIndicator()
            guard !starting, !running, !manual else { return }
        }
        problem = nil
        starting = true
        let cycle = run
        do {
            let allowed = try await notifications.requestAuthorization(options: [.alert])
            guard starting, cycle == run else { return }
            guard allowed else { stop("请在设置中允许 Clipboard 发送通知。"); return }
            let manager = CLLocationManager()
            location = manager
            manager.delegate = self
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                resumeIfAuthorized(manager)
            }
        } catch { if cycle == run { stop("请求通知权限失败，请检查系统设置。") } }
    }

    private func resumeIfAuthorized(_ manager: CLLocationManager) {
        guard location === manager, starting || running else { return }
        switch manager.authorizationStatus {
        case .notDetermined: return
        case .authorizedWhenInUse, .authorizedAlways: break
        default: stop("未获定位授权。可以在设置中允许使用 App 期间定位，或单独使用快捷指令。"); return
        }
        guard starting, UIApplication.shared.applicationState == .active else { return }
        do { try registerEvents(cycle: run) }
        catch { stop(error.localizedDescription); return }
        manager.desiredAccuracy = kCLLocationAccuracyReduced
        manager.distanceFilter = CLLocationDistanceMax
        manager.showsBackgroundLocationIndicator = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.allowsBackgroundLocationUpdates = true
        manager.startUpdatingLocation()
        beginCollection()
    }

    private func registerEvents(cycle: UUID) throws {
        try source.start { [weak self] in
            guard let self, self.run == cycle, UIApplication.shared.applicationState == .background else { return }
            self.signal()
        }
    }

    private func beginCollection() {
        progress = MonitorProgress()
        detected = 0
        testResult = nil
        saved = 0
        signals.start()
        running = true
        starting = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        resumeIfAuthorized(manager)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations _: [CLLocation]) {
        // The session indicator belongs to iOS. Never inspect the coordinates.
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard location === manager, (error as? CLError)?.code != .locationUnknown else { return }
        stop("定位会话中断，监听已停止。")
    }

    func locationManagerDidPauseLocationUpdates(_ manager: CLLocationManager) {
        if location === manager { stop("系统暂停了后台会话，请重新开启监听。") }
    }

    @objc private func locked() {
        if starting || running { stop("设备已锁定，解锁后可重新开启监听。") }
        disarmIdleControl()
        Task { await CaptureInbox.shared.releaseHistory() }
    }

    @objc private func foreground() {
        refreshIndicator()
        if let location { resumeIfAuthorized(location) }
        Task {
            if running {
                let settings = await notifications.notificationSettings()
                if running, settings.authorizationStatus == .denied { stop("通知权限已关闭，监听已停止。") }
            }
            await refreshPending()
        }
    }

    func stop(_ message: String? = nil, keepReady: Bool = false) {
        run = UUID()
        retryTask?.cancel()
        retryTask = nil
        signals.stop()
        running = false
        starting = false
        source.stop()
        #if DEBUG && targetEnvironment(simulator)
        if let message, ProcessInfo.processInfo.environment["CLIPBOARD_CONTROL_FIXTURE"] != nil {
            controlTrace += "stopped/" + message + "|"
        }
        #endif
        if let session = liveSession {
            liveSession = nil
            endingActivity = session.close(keepReady: keepReady)
            Task {
                await endingActivity?.value
                refreshIndicator()
            }
        }
        if !keepReady { disarmIdleControl() }
        location?.stopUpdatingLocation()
        location?.allowsBackgroundLocationUpdates = false
        location?.delegate = nil
        location = nil
        previousKey = nil
        testResult = nil
        clear(Array(issued))
        problem = message
    }

    private func clear(_ identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        notifications.removePendingNotificationRequests(withIdentifiers: identifiers)
        notifications.removeDeliveredNotifications(withIdentifiers: identifiers)
        issued.subtract(identifiers)
    }

    func testAfterDelay() {
        let cycle = run
        testResult = "请在 5 秒内切到其他 App，将用当前剪贴板测试一次。"
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard cycle == run, running else { return }
            guard UIApplication.shared.applicationState == .background else {
                testResult = "未切到后台，请重试。"
                return
            }
            testResult = "等待测试回传…"
            signal(test: true)
        }
    }

    private func signal(test: Bool = false) {
        guard running, UIApplication.shared.isProtectedDataAvailable else { return }
        let previousRetry = signals.pendingRetry
        guard let event = signals.signal(test: test) else {
            if test { testResult = "仍有事件等待回传，请稍后重试。" }
            return
        }
        retryTask?.cancel()
        retryTask = nil
        if let previousRetry { clear([previousRetry.notificationID]) }
        detected = signals.count
        post(event)
    }

    // Ask the existing automation to sample again, at most once for the
    // latest copy. Never read the pasteboard or put its value in a notification.
    private func retryEmpty(_ event: CopySignals.Event) {
        guard running, !event.isTest, !event.isRetry else { return }
        let cycle = run
        retryTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(600)) }
            catch { return }
            guard let self, self.run == cycle, self.running,
                  UIApplication.shared.isProtectedDataAvailable, !Task.isCancelled,
                  let followup = self.signals.retry(event) else { return }
            self.progress.retried += 1
            self.post(followup)
        }
    }

    private func post(_ event: CopySignals.Event) {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["CLIPBOARD_TEST_BATCH"] != nil {
            progress.submitted += 1
            return
        }
        #endif
        let content = UNMutableNotificationContent()
        content.title = Self.trigger
        content.body = Self.trigger + " · 等待快捷指令保存文本。"
        content.threadIdentifier = "ClipboardChanges"
        content.interruptionLevel = .passive
        let request = UNNotificationRequest(identifier: event.notificationID, content: content, trigger: nil)
        let cycle = run
        issued.insert(event.notificationID)
        Task {
            guard cycle == run, issued.contains(event.notificationID) else { return }
            do {
                try await notifications.add(request)
                if cycle == run && !event.isTest { progress.submitted += 1 }
                if cycle != run || !issued.contains(event.notificationID) { clear([event.notificationID]); return }
                let remaining = max(0, 30 - Date().timeIntervalSince(event.date))
                try await Task.sleep(for: .seconds(remaining))
                guard cycle == run, issued.contains(event.notificationID) else { return }
                if event.isTest { testResult = "测试未收到回传。请检查通知自动化、动作参数和权限。" }
                else { progress.expired += 1 }
            } catch {
                guard cycle == run, issued.contains(event.notificationID) else { return }
                if event.isTest { testResult = "未能发送测试通知。" }
                else { problem = "未能发送复制通知。" }
            }
            signals.discard(event.id)
            clear([event.notificationID])
        }
    }

    func skip() {
        guard let event = signals.claim() else { return }
        clear([event.notificationID])
        if event.isTest { testResult = "已收到测试回传，但跳过了保存。" }
        else {
            progress.returned += 1
            progress.skipped += 1
        }
    }

    func accept(_ text: String) async throws {
        guard UIApplication.shared.isProtectedDataAvailable else { throw MonitorError.locked }
        let event = signals.claim(empty: text.isEmpty)
        guard manual || event != nil else {
            guard running else { throw MonitorError.inactive }
            progress.ignored += 1
            return
        }
        if let event {
            clear([event.notificationID])
            if !event.isTest { progress.returned += 1 }
        }
        guard !text.isEmpty else {
            guard let event else { throw MonitorError.empty }
            if event.isTest { testResult = "测试未返回文本。" }
            else if !event.isRetry {
                progress.empty += 1
                retryEmpty(event)
            }
            return
        }
        let now = Date()
        let clip = PreparedClip.text(text)
        // Collapse an echoed change from our own named delivery board.
        if event?.isTest == false, previousKey == clip.key, now.timeIntervalSince(previousDate) < 2 {
            progress.duplicates += 1
            return
        }
        if event?.isTest == false {
            previousKey = clip.key
            previousDate = now
        }
        let item = CapturedItem(id: event?.id ?? UUID(), date: event?.date ?? now, clip: clip)
        let cycle = run
        do {
            try await CaptureInbox.shared.save(item)
            if cycle == run {
                if event?.isTest == true { testResult = "测试文本已保存，仍需在其他 App 复制验证。" }
                else {
                    saved += 1
                    if event?.isRetry == true { progress.recovered += 1 }
                }
                problem = nil
            }
            // Once durable, the callback can finish. For the live session, let the
            // inbox coalesce mirror updates without delaying the next shortcut.
            if running, event?.isTest == false, local {
                Task { await self.refreshPending() }
            } else {
                await refreshPending()
            }
        } catch {
            if cycle == run {
                previousKey = nil
                if event?.isTest == true { testResult = "测试写入失败。" }
                problem = "文本未能保存，请检查可用空间与共享组。"
            }
            throw error
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    // Simulate the event and Shortcuts notification transport. Use the real
    // App Intent, retry task, storage and extension for every callback.
    func simulateBatch(_ prefix: String) async throws {
        guard !running, !starting, !manual, saved == 0 else { return }
        signals.start()
        running = true
        defer { stop() }
        for suffix in ["A", "B", "C"] {
            guard let original = signals.signal() else { throw MonitorError.inactive }
            detected = signals.count
            post(original)
            if suffix == "B" {
                var emptyAction = SaveClipboardText()
                emptyAction.text = ""
                _ = try await emptyAction.perform()
                await retryTask?.value
                guard signals.pendingRetry?.id == original.id, progress.retried == 1 else {
                    throw MonitorError.inactive
                }
            }
            var action = SaveClipboardText()
            action.text = prefix + suffix
            _ = try await action.perform()
            try await Task.sleep(for: .milliseconds(160))
        }
        await refreshPending()
    }
    #endif

    func refreshPending() async {
        guard local else { return }
        paired = CaptureDelivery.hasDelivered
        await CaptureInbox.shared.updateMirror()
        do { pending = try await CaptureInbox.shared.entries().count }
        catch { problem = "暂时无法读取待存记录。" }
    }
}
