import AppIntents
import UIKit

// The system Shortcuts control runs this host-app intent. No extra extension,
// App Group or second copy of the live monitor state is needed.
struct ToggleClipboardMonitor: AppIntent {
    static var title: LocalizedStringResource = "切换复制监听"
    static var description = IntentDescription("关闭正在运行的监听，或打开 Clipboard 启动监听。首次请在复制监听页授权并设置通知自动化。")
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let monitor = CopyMonitor.shared
        if monitor.control == .stop {
            monitor.stop()
            return .result(dialog: "复制监听已停止。")
        }
        guard #available(iOS 27.0, *) else {
            return .result(dialog: "后台复制监听需要 iOS 27。")
        }
        if systemContext.currentMode == .background {
            guard systemContext.currentMode.canContinueInForeground else {
                return .result(dialog: "请打开 Clipboard 启动复制监听。")
            }
            try await continueInForeground(alwaysConfirm: false)
        }
        monitor.showSettings = true
        // State may have changed while iOS was activating the app.
        switch monitor.control {
        case .stop: return .result(dialog: "复制监听已在启动或运行中。")
        case .manual: return .result(dialog: "请先关闭「单独允许快捷指令存入」。")
        case .permission: return .result(dialog: "请先在复制监听页打开「允许快捷指令开启监听」。")
        case .start: break
        }
        await monitor.start()
        if monitor.running { return .result(dialog: "复制监听已开启。请确认已设置通知自动化。") }
        if monitor.starting { return .result(dialog: "正在启动，请在 Clipboard 完成授权。") }
        return .result(dialog: "未能启动，请查看复制监听页。")
    }
}

struct ClipboardShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleClipboardMonitor(),
                    phrases: ["切换 \(.applicationName) 复制监听"],
                    shortTitle: "切换复制监听", systemImageName: "doc.on.clipboard")
    }
}
