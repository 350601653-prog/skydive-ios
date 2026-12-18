import ActivityKit
import SwiftUI
import WidgetKit

private struct Badge: View {
    let size: CGFloat
    var body: some View {
        SkydiveEmblem(size:size,compact:true)
    }
}

@main struct SkydiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:SkydiveAttributes.self) { context in
            HStack(spacing:14) {
                Badge(size:48)
                VStack(alignment:.leading,spacing:3) {
                    Text("Skydive").font(.headline)
                    Text(context.state.title).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.secondary)
            }.padding(18)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Badge(size:40) }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing:3) {
                        Text("Skydive").font(.headline)
                        Text(context.state.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } compactLeading: {
                Badge(size:22)
            } compactTrailing: {
                if context.state == .sharing {
                    Circle().fill(.cyan).frame(width:8,height:8).accessibilityLabel("Sharing")
                } else {
                    Image(systemName:"pause.fill").font(.caption2).foregroundStyle(.secondary)
                }
            } minimal: {
                Badge(size:22)
            }
        }
    }
}
