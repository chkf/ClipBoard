import AppIntents
import SwiftUI
import UIKit

struct MonitorView: View {
    @ObservedObject var monitor: CopyMonitor
    @State private var deliver = false
    @State private var confirm = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                if monitor.running || monitor.starting {
                    Button(monitor.starting ? "取消开启" : "停止监听", role: .destructive) { monitor.stop() }
                } else if #available(iOS 27.0, *) {
                    Button("开启后台监听") { confirm = true }.disabled(monitor.manual)
                } else {
                    Text("自动监听需要 iOS 27，可在下方单独使用快捷指令。")
                }
                LabeledContent("检测到事件", value: String(monitor.detected))
                Text("已保存文本 \(monitor.saved)").accessibilityIdentifier("savedCount")
                if let message = monitor.problem {
                    Text(message).foregroundStyle(.secondary)
                    Button("系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            } header: {
                Text(monitor.running ? (monitor.detected == 0 ? "已开启，等待首次复制" : "正在监听 · 仅文本") : "后台监听 · 实验功能")
            } footer: {
                Text("使用非公开事件接口和定位会话，会耗电。位置指示会显示，App 不读取坐标。系统暂停、锁屏或退出可能中断监听。请在复制密码、验证码前停止。")
            }

            if monitor.local {
                Section {
                    LabeledContent("待键盘确认", value: String(monitor.pending))
                    Button("存入键盘") { deliver = true }
                        .accessibilityIdentifier("deliverCopies")
                } header: { Text("本地版") } footer: {
                    Text("首次请点「存入键盘」配对。随后键盘会尝试自动接收。若有遗漏，回这里手动重试。超过 3 天的待存记录会在下次同步时清理。")
                }
            }

            Section("设置通知自动化 · iOS 27") {
                Text("1. 在「快捷指令」新建个人自动化，选择「通知」，来源选 Clipboard，关键词填「Clipboard 复制事件」，选择立即运行。")
                Text("2. 添加「获取剪贴板」，再把结果作为文本传给 Clipboard 的「保存剪贴板文本」。仅处理文本，遇到空值或图片时运行「跳过此次复制」。")
                Text("3. 关闭下方的单独存入开关，开启后台监听。先复制无敏感信息的短句，再发测试通知并切到其他 App。")
                if monitor.running {
                    Button("5 秒后发测试通知") { monitor.testAfterDelay() }
                    if let result = monitor.testResult { Text(result).font(.subheadline) }
                }
                Text("测试不计入上方统计。快捷指令读取的是执行时的内容，快速连拷可能漏掉中间项。").foregroundStyle(.secondary)
            }
            Section {
                Toggle("单独允许快捷指令存入", isOn: Binding(get: { monitor.manual }, set: monitor.allowShortcuts))
                    .disabled(monitor.starting || monitor.running)
                    .accessibilityIdentifier("allowShortcut")
            } footer: {
                Text("不申请定位。可用操作按钮等运行同样的两个动作，需自行触发。该开关会保留，关闭后停止接收。")
            }
        }
        .navigationTitle("复制监听")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $deliver, onDismiss: { Task { await monitor.refreshPending() } }) {
            CaptureDeliveryView()
        }
        .alert("开启后台复制监听？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("继续") { Task { await monitor.start() } }
        } message: {
            Text("请先设置通知自动化。运行时需允许通知和使用期间定位，会将其他 App 中复制的文本（可能含密码）保存在本机。可随时在这里停止。")
        }
        .task {
            await monitor.refreshPending()
            #if DEBUG && targetEnvironment(simulator)
            if let prefix = ProcessInfo.processInfo.environment["CLIPBOARD_TEST_BATCH"], monitor.saved == 0 {
                monitor.allowShortcuts(true)
                defer { monitor.allowShortcuts(false) }
                for suffix in ["A", "B", "C"] {
                    var action = SaveClipboardText()
                    action.text = prefix + suffix
                    do { _ = try await action.perform() } catch { return }
                }
            }
            #endif
        }
    }
}
