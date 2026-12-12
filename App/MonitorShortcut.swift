import AppIntents
import ActivityKit

// A LiveActivityIntent can request a Live Activity without presenting the host UI.
// Keep the type name stable so existing Shortcuts bindings still work.
struct ToggleClipboardMonitor: LiveActivityIntent {
    static var title: LocalizedStringResource = "切换复制监听"
    static var description = IntentDescription("在后台启停复制监听。首次请在 Clipboard 授权通知、使用期间定位和快捷指令，允许实时活动。")
    static var supportedModes: IntentModes { .background }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let reply = await CopyMonitor.shared.toggleFromShortcut()
        #if DEBUG && targetEnvironment(simulator)
        CopyMonitor.shared.recordControlState(reply)
        #endif
        return .result(dialog: "\(reply)")
    }
}

struct ClipboardShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ToggleClipboardMonitor(),
                    phrases: ["切换 \(.applicationName) 复制监听"],
                    shortTitle: "切换复制监听", systemImageName: "doc.on.clipboard")
    }
}
