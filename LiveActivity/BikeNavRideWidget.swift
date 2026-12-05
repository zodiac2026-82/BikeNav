import ActivityKit
import SwiftUI
import WidgetKit

@main
struct BikeNavRideWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RideActivityAttributes.self) { context in
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: context.state.symbol)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("BikeNav")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(context.state.instruction)
                        .font(.headline)
                        .lineLimit(3)
                    if let distance = context.state.distance {
                        Text(distance)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                    }
                }
                Spacer(minLength: 0)
            }
            .padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.symbol)
                        .foregroundStyle(.blue)
                        .accessibilityHidden(true)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let distance = context.state.distance {
                        Text(distance)
                            .font(.subheadline.monospacedDigit())
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.instruction)
                        .font(.headline)
                        .lineLimit(2)
                }
            } compactLeading: {
                Image(systemName: context.state.symbol)
                    .foregroundStyle(.blue)
            } compactTrailing: {
                if let distance = context.state.distance {
                    Text(distance)
                        .font(.caption.monospacedDigit())
                }
            } minimal: {
                Image(systemName: context.state.symbol)
                    .foregroundStyle(.blue)
            }
        }
    }
}
