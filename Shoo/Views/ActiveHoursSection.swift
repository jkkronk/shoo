import SwiftUI

/// Settings' "Active hours": the days and times Shoo may watch. Outside them the camera is off.
struct ActiveHoursSection: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Section("Active hours") {
            Toggle(isOn: $settings.scheduleEnabled) {
                Text("Only watch at certain times")
                Text("Outside these hours the camera is off.")
            }
            if settings.scheduleEnabled {
                LabeledContent("Days") {
                    HStack(spacing: 4) {
                        ForEach(Self.weekdays(), id: \.number) { day in
                            dayToggle(day)
                        }
                    }
                }
                DatePicker("From", selection: time($settings.activeStartMinutes), displayedComponents: .hourAndMinute)
                DatePicker("Until", selection: time($settings.activeEndMinutes), displayedComponents: .hourAndMinute)
                if let note {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Spells out the settings that are easy to get wrong.
    private var note: String? {
        if settings.activeWeekdays.isEmpty { return "No days are selected, so Shoo won't watch at all." }
        if settings.activeStartMinutes == settings.activeEndMinutes { return "Watches all day." }
        if settings.activeStartMinutes > settings.activeEndMinutes { return "Ends the next morning." }
        return nil
    }

    // MARK: - Days

    struct Weekday {
        /// `Calendar`'s number for the day: 1 = Sunday … 7 = Saturday.
        let number: Int
        let initial: String
        let name: String
        var set: WeekdaySet { WeekdaySet(rawValue: 1 << (number - 1)) }
    }

    /// The days in the user's order: weeks start on Monday in some places and on Sunday in others.
    static func weekdays(calendar: Calendar = .current) -> [Weekday] {
        (0..<7).map { offset in
            let index = (calendar.firstWeekday - 1 + offset) % 7
            return Weekday(
                number: index + 1,
                initial: calendar.veryShortStandaloneWeekdaySymbols[index],
                name: calendar.standaloneWeekdaySymbols[index])
        }
    }

    private func dayToggle(_ day: Weekday) -> some View {
        Toggle(isOn: Binding(
            get: { settings.activeWeekdays.contains(day.set) },
            set: { isOn in
                if isOn {
                    settings.activeWeekdays.insert(day.set)
                } else {
                    settings.activeWeekdays.remove(day.set)
                }
            }
        )) {
            Text(day.initial)
        }
        .toggleStyle(DayToggleStyle())
        .help(day.name)
        .accessibilityLabel(day.name)
    }

    // MARK: - Times

    /// The pickers work with dates, the settings with minutes since midnight. The day itself is
    /// arbitrary; this one has no clock change in any time zone.
    private func time(_ minutes: Binding<Int>) -> Binding<Date> {
        Binding(
            get: { Self.date(minutes: minutes.wrappedValue) },
            set: { minutes.wrappedValue = Self.minutes(of: $0) }
        )
    }

    private static let referenceDay = DateComponents(year: 2025, month: 1, day: 15)

    static func date(minutes: Int, calendar: Calendar = .current) -> Date {
        var components = referenceDay
        components.hour = minutes / 60
        components.minute = minutes % 60
        return calendar.date(from: components) ?? Date()
    }

    static func minutes(of date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}

/// A round button, filled with the accent color when on. The system's button toggles turn gray
/// when the window is inactive, and then it's hard to see which days are selected.
private struct DayToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .font(.callout)
                .foregroundStyle(configuration.isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .frame(width: 26, height: 26)
                .background(Circle().fill(configuration.isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
