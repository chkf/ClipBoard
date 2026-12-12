import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ClipboardStatus: Widget {
    private func caption(_ ready: Bool) -> String {
        ready ? "复制监听中" : "正在启动复制监听"
    }

    private func symbol(_ ready: Bool) -> some View {
        Image(systemName: ready ? "doc.on.clipboard.fill" : "hourglass")
            .foregroundStyle(ready ? Color.mint : Color.orange)
            .accessibilityLabel(caption(ready))
    }

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MonitorAttributes.self) { context in
            HStack(spacing: 14) {
                symbol(context.state.ready).font(.title)
                VStack(alignment: .leading, spacing: 4) {
                    Text(caption(context.state.ready)).font(.headline)
                    Text("再次运行「切换复制监听」可停止").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Text(context.attributes.startedAt, style: .time).font(.subheadline).monospacedDigit()
            }.padding(16)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack {
                        symbol(context.state.ready)
                        Text(caption(context.state.ready)).font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.startedAt, style: .time).monospacedDigit()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text("再次运行「切换复制监听」可停止").font(.caption).foregroundStyle(.secondary)
                }
            } compactLeading: {
                symbol(context.state.ready)
            } compactTrailing: {
                Text(context.state.ready ? "监听" : "启动").font(.caption2)
            } minimal: {
                symbol(context.state.ready)
            }
        }
    }
}
