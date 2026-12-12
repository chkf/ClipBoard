import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ClipboardStatus: Widget {
    private func caption(_ context: ActivityViewContext<MonitorAttributes>) -> String {
        if context.state.ready { return "复制监听中" }
        return context.attributes.keepReady ? "开关待命 · 监听已关" : "正在启动复制监听"
    }

    private func symbol(_ ready: Bool) -> some View {
        Image(systemName: ready ? "doc.on.clipboard.fill" : "hourglass")
            .foregroundStyle(ready ? Color.mint : Color.orange)
            .accessibilityLabel(ready ? "复制监听中" : "监听未开启")
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MonitorAttributes.self) { context in
            HStack(spacing: 14) {
                symbol(context.state.ready).font(.title)
                VStack(alignment: .leading, spacing: 4) {
                    Text(caption(context)).font(.headline)
                    Text(context.state.ready ? "再次运行「切换复制监听」可停止" : "Clipboard · 未在记录").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(context.attributes.startedAt, style: .time).font(.subheadline).monospacedDigit()
            }.padding(16)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack {
                        symbol(context.state.ready)
                        Text(caption(context)).font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.startedAt, style: .time).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.ready ? "再次运行「切换复制监听」可停止" : "Clipboard · 未在记录").font(.caption).foregroundStyle(.secondary)
                }
            } compactLeading: {
                symbol(context.state.ready)
            } compactTrailing: {
                Text(context.state.ready ? "监听" : context.attributes.keepReady ? "已关" : "启动").font(.caption2)
            } minimal: {
                symbol(context.state.ready)
            }
        }
    }
}
