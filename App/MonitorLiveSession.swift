import ActivityKit
import CoreLocation
import Foundation

/// Only used by the background intent. The foreground button keeps its existing
/// CLLocationManager path. An Activity alone does not guarantee execution time.
@MainActor final class MonitorLiveSession {
    private typealias Indicator = Activity<MonitorAttributes>
    private let activity: Indicator
    private var lifecycle: Task<Void, Never>?
    private var updates: Task<Void, Never>?
    private(set) var ready = false
    private(set) var notInUse = false

    var visible: Bool { activity.activityState == .active }
    static var widgetInstalled: Bool {
        guard let root = Bundle.main.builtInPlugInsURL,
              let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return false }
        return children.contains { url in
            guard url.pathExtension == "appex",
                  let info = Bundle(url: url)?.object(forInfoDictionaryKey: "NSExtension") as? [String: Any] else { return false }
            return info["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension"
        }
    }
    static var allowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }
    private static var prepared: Indicator? {
        Indicator.activities.first {
            $0.activityState == .active && $0.attributes.keepReady && !$0.content.state.ready
        }
    }
    static var isPrepared: Bool { prepared != nil }
    static var hasIndicator: Bool { !Indicator.activities.isEmpty }

    // Optional foreground setup. No event source and no Core Location work
    // while idle. iOS owns the lifetime of the card, including its expiry.
    static func prepare() throws {
        let content = ActivityContent(state: MonitorAttributes.ContentState(ready: false), staleDate: nil)
        _ = try Indicator.request(attributes: .init(startedAt: Date(), keepReady: true),
                                  content: content, pushType: nil)
    }
    static func endOrphans() async {
        for item in Indicator.activities { await item.end(nil, dismissalPolicy: .immediate) }
    }

    init() throws {
        if let existing = Self.prepared {
            activity = existing
            return
        }
        let content = ActivityContent(state: MonitorAttributes.ContentState(ready: false), staleDate: nil)
        activity = try Indicator.request(attributes: .init(startedAt: Date(), keepReady: false), content: content, pushType: nil)
    }

    func observe(onFailure: @escaping @MainActor (String) -> Void) {
        lifecycle = Task { [weak self, activity] in
            for await state in activity.activityStateUpdates {
                guard self != nil, !Task.isCancelled else { return }
                if state == .dismissed || state == .ended || state == .stale {
                    onFailure("实时活动已关闭，复制监听已停止。")
                    return
                }
            }
            if !Task.isCancelled { onFailure("实时活动不可用，复制监听已停止。") }
        }

        #if DEBUG && targetEnvironment(simulator)
        // This fixture exercises the real ActivityKit request but no private
        // event source, user notifications or location services.
        if Self.simulatedUpdates { ready = true; return }
        #endif
        updates = Task { [weak self] in
            do {
                for try await update in CLLocationUpdate.liveUpdates() {
                    guard let self, !Task.isCancelled else { return }
                    // Consume diagnostics only. Do not access update.location.
                    if update.authorizationDenied || update.authorizationDeniedGlobally ||
                       update.authorizationRestricted || update.serviceSessionRequired {
                        onFailure("系统拒绝后台定位会话，请检查定位权限。")
                        return
                    }
                    if update.insufficientlyInUse {
                        self.notInUse = true
                        if self.ready {
                            onFailure("系统中断了后台定位会话，复制监听已停止。")
                            return
                        }
                        // ActivityKit and Core Location may not agree immediately.
                        continue
                    }
                    self.notInUse = false
                    if !update.authorizationRequestInProgress && !update.locationUnavailable {
                        self.ready = true
                    }
                }
            } catch { /* Never log service payloads. */ }
            if !Task.isCancelled { onFailure("定位更新已结束，复制监听已停止。") }
        }
    }

    func markRunning() async {
        let content = ActivityContent(state: MonitorAttributes.ContentState(ready: true), staleDate: nil)
        await activity.update(content)
    }

    func close(keepReady: Bool) -> Task<Void, Never> {
        lifecycle?.cancel()
        updates?.cancel()
        return Task { [activity] in
            if keepReady && activity.attributes.keepReady && activity.activityState == .active {
                await activity.update(ActivityContent(state: .init(ready: false), staleDate: nil))
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    static var simulatedUpdates: Bool {
        ProcessInfo.processInfo.environment["CLIPBOARD_CONTROL_FIXTURE"] == "activity"
    }
    #endif
}
