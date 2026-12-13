import ActivityKit
import WidgetKit
import SwiftUI

private struct CompanionCard: View {
    let context: ActivityViewContext<LaneActivity>
    private var valid: Bool { !context.isStale && context.state.distance != nil }
    var body: some View {
        HStack(spacing:8) {
            VStack(spacing:3) {
                Image(systemName:"car.rear.fill").font(.title3)
                Image(systemName:"line.3.horizontal").font(.caption2)
                Image(systemName:"car.rear.fill").font(.title3)
            }.foregroundStyle(valid && context.state.caution ? Color.orange : Color.mint).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:2) {
                Text("LaneView · Ước tính").font(.caption2).foregroundStyle(.secondary)
                Text(valid ? "\(context.state.distance ?? 0) m" : "—").font(.title2.bold()).monospacedDigit().foregroundStyle(valid && context.state.caution ? Color.orange : Color.primary)
                if valid,let r=context.state.reference {Text("Tham chiếu \(r) m").font(.caption2)}
                if valid,let m=context.state.margin {Text("Biên thử ±\(m) m").font(.caption2)}
                Text(valid ? (context.state.caution ? "Nên tăng cự ly" : "Tham khảo") : "Không có số đo mới").font(.caption2).lineLimit(2)
            }
            Spacer(minLength:0)
        }.padding(8)
    }
}
struct LaneLiveWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:LaneActivity.self) { context in
            CompanionCard(context:context).activityBackgroundTint(Color.black.opacity(0.8))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {CompanionCard(context:context)}
            } compactLeading: {Image(systemName:"car.rear.fill").foregroundStyle(.mint)} compactTrailing: {
                Text(!context.isStale ? context.state.distance.map{"\($0)m"} ?? "—" : "—").monospacedDigit()
            } minimal: {Image(systemName:"car.rear.fill")}
        }.supplementalActivityFamilies([.small])
    }
}
// Static widget deliberately never displays old range data.
struct LaneEntry: TimelineEntry {let date:Date}
struct LaneProvider: TimelineProvider {
    func placeholder(in context:Context)->LaneEntry {LaneEntry(date:Date())}
    func getSnapshot(in context:Context,completion:@escaping (LaneEntry)->Void){completion(LaneEntry(date:Date()))}
    func getTimeline(in context:Context,completion:@escaping (Timeline<LaneEntry>)->Void){completion(Timeline(entries:[LaneEntry(date:Date())],policy:.never))}
}
struct LaneStatusWidget:Widget {
    var body:some WidgetConfiguration {
        StaticConfiguration(kind:"LaneViewStatus",provider:LaneProvider()){_ in
            VStack(alignment:.leading,spacing:6){Image(systemName:"car.rear.fill").foregroundStyle(.mint).font(.title2);Text("LaneView").font(.headline);Text("Mở Live Activity trên iPhone khi xe đỗ.").font(.caption)}.containerBackground(for:.widget){Color.black.opacity(0.12)}
        }.configurationDisplayName("LaneView").description("Khởi động trên iPhone; cự ly chỉ hiện trong Live Activity.").supportedFamilies([.systemSmall])
    }
}
@main struct LaneWidgets:WidgetBundle {var body:some Widget {LaneStatusWidget();LaneLiveWidget()}}
