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

    static var allowed: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }
    static var hasIndicator: Bool { !Indicator.activities.isEmpty }
    static func endOrphans() async {
        for item in Indicator.activities { await item.end(nil, dismissalPolicy: .immediate) }
    }

    init() throws {
        let content = ActivityContent(state: MonitorAttributes.ContentState(ready: false), staleDate: nil)
        activity = try Indicator.request(attributes: .init(startedAt: Date()), content: content, pushType: nil)
    }

    func observe(onFailure: @escaping @MainActor (String) -> Void) {
        lifecycle = Task { [weak self, activity] in
            for await state in activity.activityStateUpdates {
                guard self != nil, !Task.isCancelled else { return }
                if state == .dismissed || state == .ended {
                    onFailure("实时活动已关闭，复制监听已停止。")
                    return
                }
            }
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

    func close() -> Task<Void, Never> {
        lifecycle?.cancel()
        updates?.cancel()
        return Task { [activity] in await activity.end(nil, dismissalPolicy: .immediate) }
    }

    #if DEBUG && targetEnvironment(simulator)
    static var simulatedUpdates: Bool {
        ProcessInfo.processInfo.environment["CLIPBOARD_CONTROL_FIXTURE"] == "activity"
    }
    #endif
}
