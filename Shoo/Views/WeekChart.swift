import SwiftUI

/// Reminders per day over the last week, as seven small bars. Today is in the accent color and
/// the days before it are muted; hovering a bar gives its exact count.
struct WeekChart: View {
    let days: [CatchStatsStore.Day]

    private static let height: CGFloat = 32

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Last 7 days")
                Spacer()
                Text("Most in a day: \(busiest)").monospacedDigit()
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(alignment: .bottom, spacing: 0) {
                ForEach(days) { day in
                    bar(for: day)
                }
            }
        }
    }

    private var busiest: Int { days.map(\.reminders).max() ?? 0 }

    private func bar(for day: CatchStatsStore.Day) -> some View {
        let isToday = day.id == days.last?.id
        return VStack(spacing: 0) {
            UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                .fill(isToday ? AnyShapeStyle(.tint) : AnyShapeStyle(.tint.opacity(0.4)))
                .frame(width: 16, height: barHeight(day.reminders))
                .frame(height: Self.height, alignment: .bottom)
            Divider()
            Text(day.date, format: .dateTime.weekday(.narrow))
                .font(.caption2)
                .foregroundStyle(isToday ? .primary : .secondary)
                .padding(.top, 3)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())  // the whole column reacts to hovering, not just the bar
        .help(Self.summary(of: day))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.summary(of: day))
    }

    /// Proportional to the count, but never so low that a single reminder disappears.
    private func barHeight(_ reminders: Int) -> CGFloat {
        guard reminders > 0 else { return 0 }
        return max(3, Self.height * CGFloat(reminders) / CGFloat(busiest))
    }

    static func summary(of day: CatchStatsStore.Day) -> String {
        let date = day.date.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        return "\(date): \(day.reminders) reminder\(day.reminders == 1 ? "" : "s")"
    }
}

#Preview {
    let today = Calendar.current.startOfDay(for: Date())
    return WeekChart(days: [4, 9, 0, 6, 3, 1, 2].enumerated().map { index, reminders in
        CatchStatsStore.Day(date: today.addingTimeInterval(Double(index - 6) * 86_400), reminders: reminders)
    })
    .padding()
    .frame(width: 270)
}
