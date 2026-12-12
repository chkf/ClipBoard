import SwiftUI
import UIKit

struct KeyboardSetupView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    private enum Panel: String, Identifiable {
        case trial, settings
        var id: String { rawValue }
    }
    @State private var panel: Panel?
    @ObservedObject private var monitor = CopyMonitor.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    #if DEBUG && targetEnvironment(simulator)
                    if ProcessInfo.processInfo.environment["CLIPBOARD_CONTROL_FIXTURE"] != nil {
                        if !monitor.controlTrace.isEmpty {
                            Text(monitor.controlTrace).accessibilityIdentifier("controlTrace")
                        }
                        if let message = monitor.problem {
                            Text(message).accessibilityIdentifier("controlFailure")
                        }
                        Button(monitor.permitsControl ? "Enabled" : "Disabled") {
                            monitor.permitsControl.toggle()
                        }.accessibilityIdentifier("testControlPermission")
                        Button(monitor.indicatorAvailable ? "Release" : "Prepare") {
                            Task { await monitor.prepareControl() }
                        }.accessibilityIdentifier("testPrepare")
                    }
                    #endif
                    VStack(alignment: .leading, spacing: 15) {
                        Label("启用键盘", systemImage: "keyboard").font(.title3.bold())
                        Text("在「设置」→「通用」→「键盘」→「键盘」中添加 Clipboard，再打开「允许完全访问」。")
                            .foregroundStyle(.secondary)
                        Button("打开系统设置") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                        .buttonStyle(.bordered).controlSize(.large)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))

                    VStack(alignment: .leading, spacing: 15) {
                        Label("试用键盘", systemImage: "text.cursor").font(.title3.bold())
                        Text("先复制一段文字，在输入框里切到 Clipboard，点一下记录即可插入。")
                            .foregroundStyle(.secondary)
                        Button { panel = .trial } label: {
                            Text("打开试用输入框").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent).controlSize(.large).accessibilityIdentifier("tryKeyboard")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                    NavigationLink {
                        CategoryManagement()
                    } label: {
                        HStack {
                            Label("分类管理", systemImage: "folder").font(.headline)
                            Spacer()
                            Image(systemName: "chevron.right").font(.subheadline).foregroundStyle(.secondary)
                        }.padding(20).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                    }.buttonStyle(.plain).accessibilityIdentifier("manageCategories")
                    Button {
                        monitor.showSettings = true
                    } label: {
                        HStack {
                            Label("复制监听", systemImage: "doc.on.clipboard").font(.headline)
                            Spacer()
                            Text(monitor.statusTitle)
                                .foregroundStyle(monitor.running ? Color.green : Color.secondary)
                            Image(systemName: "chevron.right").font(.subheadline).foregroundStyle(.secondary)
                        }.padding(20).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
                    }.buttonStyle(.plain).accessibilityIdentifier("monitorSettings")
                }
                .frame(maxWidth: 580, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Clipboard")
            .navigationDestination(isPresented: $monitor.showSettings) {
                MonitorView(monitor: monitor)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("键盘设置", systemImage: "gearshape") { panel = .settings }
                        .accessibilityIdentifier("openKeyboardSettings")
                }
            }
        }
        .sheet(item: $panel) { current in
            NavigationStack {
                VStack(alignment: .leading, spacing: 14) {
                    Text(current == .settings ? "下方选项直接保存到键盘。如果出现其他输入法，请用地球键选 Clipboard。" : "如果看到的是其他键盘，长按地球键选择 Clipboard。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if current == .settings {
                        TrialInput(settings: true).frame(height: 1).accessibilityHidden(true)
                        Spacer(minLength: 0)
                    } else {
                        TrialInput(settings: false)
                            .background(.background, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding(18)
                .background(Color(uiColor: .systemGroupedBackground))
                .navigationTitle(current == .settings ? "键盘设置" : "试用键盘").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { panel = nil }.accessibilityIdentifier("finishTrial")
                    }
                }
            }
            .presentationDetents(current == .settings ? [.medium] : [.large])
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { panel = nil }
        }
    }
}

struct TrialInput: UIViewControllerRepresentable {
    let settings: Bool
    var request: CategoryRequest? = nil
    var acknowledged: (() -> Void)? = nil
    func makeUIViewController(context: Context) -> TrialController {
        let controller = TrialController()
        controller.settings = settings
        controller.request = request
        controller.acknowledged = acknowledged
        return controller
    }
    func updateUIViewController(_ controller: TrialController, context: Context) {}
}

final class TrialController: UIViewController, UITextViewDelegate {
    private let editor = TrialTextView()
    var settings = false
    var request: CategoryRequest?
    var acknowledged: (() -> Void)?
    override func loadView() {
        editor.backgroundColor = .clear
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainerInset = UIEdgeInsets(top: 14, left: 10, bottom: 14, right: 10)
        editor.accessibilityIdentifier = "trialInput"
        editor.accessibilityLabel = "试用输入框"
        if settings || request != nil {
            editor.textContentType = UITextContentType(rawValue: request == nil ? ClipboardInputMode.settingsContext : CategoryRequest.context)
            editor.text = request?.input ?? ClipboardInputMode.settingsContext
            editor.delegate = self
            editor.textColor = .clear
            editor.tintColor = .clear
            editor.autocorrectionType = .no
            editor.returnKeyType = .join
            editor.isAccessibilityElement = false
        }
        view = editor
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if settings || request != nil { editor.selectedTextRange = editor.textRange(from: editor.beginningOfDocument, to: editor.endOfDocument) }
        editor.becomeFirstResponder()
        if settings || request != nil { editor.selectedTextRange = editor.textRange(from: editor.beginningOfDocument, to: editor.endOfDocument) }
    }
    func textViewDidChange(_ textView: UITextView) {
        guard let request, textView.text == request.receipt else { return }
        self.request = nil
        acknowledged?()
    }
}

private final class TrialTextView: UITextView {
    override var textInputContextIdentifier: String? { "Clipboard.keyboard.trial" }
    override var textInputMode: UITextInputMode? { ClipboardInputMode.enabled ?? super.textInputMode }
}
