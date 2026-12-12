import SwiftUI
import UIKit

struct MonitorView: View {
    @ObservedObject var monitor: CopyMonitor
    @State private var deliver = false
    @State private var confirm = false
    @State private var confirmStandby = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            session
            if monitor.local { delivery }
            automation
            control
            Section {
                Toggle("单独允许快捷指令存入", isOn: Binding(get: { monitor.manual }, set: monitor.allowShortcuts))
                    .disabled(monitor.starting || monitor.running)
                    .accessibilityIdentifier("allowShortcut")
            } header: { Text("手动保存") } footer: {
                Text("只想按操作按钮保存一条时使用。不申请定位，关闭后停止单独接收。使用后台监听时请关闭此项。")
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
            Text("需先在快捷指令中设置通知自动化，否则只能检测到变化。运行时需允许通知和使用期间定位，会将复制的文本（可能含密码）保存在本机。可随时停止。")
        }
        .task {
            monitor.refreshIndicator()
            await monitor.refreshPending()
            #if DEBUG && targetEnvironment(simulator)
            if let prefix = ProcessInfo.processInfo.environment["CLIPBOARD_TEST_BATCH"] {
                try? await monitor.simulateBatch(prefix)
            }
            #endif
        }
    }

    private var session: some View {
        Section {
            if monitor.running || monitor.starting {
                Button(monitor.starting ? "取消开启" : "停止监听", role: .destructive) { monitor.stop() }
            } else if #available(iOS 27.0, *) {
                Button("开启后台监听") { confirm = true }.disabled(monitor.manual)
            } else {
                Text("自动监听需要 iOS 27，可在下方单独使用快捷指令。")
            }
            Text("检测到事件 \(monitor.detected) · 已提交通知 \(monitor.progress.submitted)")
                .accessibilityIdentifier("copyEvents")
            Text("快捷指令回传 \(monitor.progress.returned)").accessibilityIdentifier("returnedCount")
            Text("已保存文本 \(monitor.saved)").accessibilityIdentifier("savedCount")
            if monitor.progress.empty > 0 {
                Text("空回传 \(monitor.progress.empty) · 重试 \(monitor.progress.retried) · 重试补存 \(monitor.progress.recovered)")
                    .font(.subheadline).accessibilityIdentifier("retryCount")
            }
            if monitor.progress.skipped + monitor.progress.ignored + monitor.progress.duplicates + monitor.progress.expired > 0 {
                Text("跳过 \(monitor.progress.skipped) · 未匹配 \(monitor.progress.ignored) · 重复 \(monitor.progress.duplicates) · 超时 \(monitor.progress.expired)")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if let message = monitor.problem {
                Text(message).foregroundStyle(.secondary)
                Button("系统设置") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            if let hint = monitor.progress.hint(events: monitor.detected, saved: monitor.saved) {
                Label(hint, systemImage: "info.circle").font(.subheadline).accessibilityIdentifier("monitorHint")
            }
            if monitor.running {
                Button("5 秒后发测试通知") { monitor.testAfterDelay() }
                if let result = monitor.testResult { Text(result).font(.subheadline) }
            }
        } header: {
            Text("后台监听 · \(monitor.statusTitle)")
        } footer: {
            Text("实验功能使用非公开事件接口和定位会话，会耗电。显示定位指示，不读取坐标。锁屏、强退或系统暂停可能中断监听。复制密码或验证码前请停止。")
        }
    }

    private var delivery: some View {
        Section {
            Button("存入键盘") { deliver = true }.accessibilityIdentifier("deliverCopies")
            LabeledContent("待键盘确认", value: String(monitor.pending))
        } header: {
            Text(monitor.paired ? "本地版 · 已配对" : "本地版 · 需要配对")
        } footer: {
            Text(monitor.paired
                 ? "键盘会尝试自动接收。有遗漏时点「存入键盘」补传，超过 3 天的待存记录在下次同步时清理。"
                 : "首次点「存入键盘」，切到 Clipboard 键盘再点一次「存入键盘」。如显示配对码，请核对一致后允许。")
        }
    }

    private var automation: some View {
        Section("必做 · iOS 27 通知自动化") {
            Text("只安装和签名不会自动保存。请打开「快捷指令」→「自动化」→「＋」→「通知」。")
            Text("1. 顶部设为「我收到来自 Clipboard 的通知时」。打开「自动化」，下方「通知」可以关闭，先不加筛选。请在 iPhone 设置里允许 Clipboard 发送通知。")
            Text("2. 点底部「搜索」添加「获取剪贴板」，再搜索「保存剪贴板文本」，选带 Clipboard 图标的动作。点文本参数，选上一步的「剪贴板」输出，别选通知正文。")
            Text("3. 关闭「单独允许快捷指令存入」并开启监听。准备一句普通文本，回到 Clipboard 点「5 秒后发测试通知」，5 秒内切到其他 App。按系统提示授权后回来查看结果。测试单独计数。")
            Button("打开快捷指令") {
                if let url = URL(string: "shortcuts://") { openURL(url) }
            }
            Text("只支持文本。最新一次复制传回空值时会再发一次通知，通知和回传次数可能多于复制次数。「跳过此次复制」不会重试。快速连拷可能覆盖尚未读取的内容。")
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var control: some View {
        Section {
            Toggle("允许快捷指令开启监听", isOn: $monitor.permitsControl)
                .accessibilityIdentifier("allowMonitorControl")
            if (monitor.permitsControl || monitor.indicatorAvailable) && !monitor.running && !monitor.starting {
                Button(monitor.indicatorAvailable ? "结束待命" : "准备后台开关") {
                    if monitor.indicatorAvailable { Task { await monitor.prepareControl() } }
                    else { confirmStandby = true }
                }
                .disabled(monitor.manual && !monitor.indicatorAvailable)
                .alert("允许后台开关待命？", isPresented: $confirmStandby) {
                    Button("取消", role: .cancel) {}
                    Button("准备") { Task { await monitor.prepareControl() } }
                } message: {
                    Text("待命期间会保留后台定位会话和实时活动，可能显示定位指示并耗电。关闭监听后不再接收定位更新或复制事件。点「结束待命」完全关闭。")
                }
                Text("若后台新建活动失败，先点「准备后台开关」。停止监听后回到待命，不采集文本，定位会话和状态卡片保留。点「结束待命」可完全关闭。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            if monitor.permitsControl {
                Text("在「快捷指令」新建一条指令，只添加 Clipboard 的「切换复制监听」。长按控制中心空白处 → 添加控制 → 快捷指令 → 选取这条指令。")
                Text("首次先在本页开启再停止一次，允许通知、使用期间定位和实时活动。之后按一次在后台尝试启动，再按一次停止。若系统拒绝，快捷指令会提示原因，不会打开 Clipboard。")
            }
        } header: { Text("控制中心 · 可选") } footer: {
            Text("请勿把切换动作放入通知自动化。实时活动只显示状态与启动时间。关闭授权不会停止当前监听，需另按一次停止。")
        }
    }
}
