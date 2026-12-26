import Foundation

/// Pure value types backing ``AppSettings``. Deliberately free of AppKit/AVFoundation so
/// they stay trivially unit-testable (see `ActiveScheduleTests`).
///
/// Alert channels are modeled as independent toggles
/// (`overlayEnabled`/`soundEnabled`/`notificationEnabled`) on ``AppSettings``.

/// Which gesture types Shoo flags. ``DetectorConfig/applying(gestures:)`` maps them to face regions.
struct GestureMask: OptionSet {
    let rawValue: Int

    static let nailBiting   = GestureMask(rawValue: 1 << 0)
    static let nosePicking  = GestureMask(rawValue: 1 << 1)
    static let lipBiting    = GestureMask(rawValue: 1 << 2)
    static let hairPulling  = GestureMask(rawValue: 1 << 3)

    /// Every known gesture.
    static let all: GestureMask = [.nailBiting, .nosePicking, .lipBiting, .hairPulling]
}

/// A bitmask of weekdays (Sunday = bit 0 … Saturday = bit 6), matching `Calendar`'s
/// 1-based `weekday` component (Sunday == 1).
struct WeekdaySet: OptionSet {
    let rawValue: Int

    static let sunday    = WeekdaySet(rawValue: 1 << 0)
    static let monday    = WeekdaySet(rawValue: 1 << 1)
    static let tuesday   = WeekdaySet(rawValue: 1 << 2)
    static let wednesday = WeekdaySet(rawValue: 1 << 3)
    static let thursday  = WeekdaySet(rawValue: 1 << 4)
    static let friday    = WeekdaySet(rawValue: 1 << 5)
    static let saturday  = WeekdaySet(rawValue: 1 << 6)

    /// All seven days.
    static let all: WeekdaySet = [.sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday]
    /// Monday…Friday.
    static let weekdays: WeekdaySet = [.monday, .tuesday, .wednesday, .thursday, .friday]

    /// Whether the set contains the given `Calendar` weekday component (1 = Sunday … 7 = Saturday).
    func contains(calendarWeekday weekday: Int) -> Bool {
        guard (1...7).contains(weekday) else { return false }
        return contains(WeekdaySet(rawValue: 1 << (weekday - 1)))
    }
}

/// A pure description of "active hours". The whole point of this type is its
/// ``isActive(at:calendar:)`` function — the unit-tested core of the scheduling feature.
struct ActiveSchedule: Equatable {
    var enabled: Bool
    var weekdays: WeekdaySet
    /// Minutes since local midnight (0…1439).
    var startMinutes: Int
    /// Minutes since local midnight (0…1439).
    var endMinutes: Int

    /// Whether watching is permitted at `date`.
    ///
    /// Uses minutes-since-midnight comparisons (never absolute-time arithmetic) so DST
    /// transitions and overnight windows behave correctly. Cases:
    /// - Disabled → always active.
    /// - `start == end` → treated as "all day" (active the whole selected day).
    /// - `start < end` → active inside `[start, end)` on a selected day.
    /// - `start > end` → overnight window: from `start` on a selected day until `end` the next
    ///   morning, whether or not that next day is selected.
    func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled else { return true }

        let components = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard
            let weekday = components.weekday,
            let hour = components.hour,
            let minute = components.minute
        else {
            return true  // fail-open: never block on a malformed calendar result
        }

        let today = weekdays.contains(calendarWeekday: weekday)
        let now = hour * 60 + minute
        if startMinutes == endMinutes {
            return today  // all-day window
        } else if startMinutes < endMinutes {
            return today && now >= startMinutes && now < endMinutes
        } else if now >= startMinutes {
            // Overnight, e.g. 22:00 → 06:00: the evening it starts…
            return today
        } else {
            // …and the morning after, which belongs to the day before.
            let yesterday = weekday == 1 ? 7 : weekday - 1
            return now < endMinutes && weekdays.contains(calendarWeekday: yesterday)
        }
    }

    /// The next time after `date` that ``isActive(at:calendar:)`` changes, or nil if it never
    /// does (scheduling is off, no day is selected, or every day is active all day).
    func nextChange(after date: Date, calendar: Calendar = .current) -> Date? {
        let isActiveNow = isActive(at: date, calendar: calendar)
        // It can only change at the window's edges, or at midnight for an all-day window. Each
        // pattern repeats weekly, so a week ahead (plus today) covers everything.
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: date) else { continue }
            let change = Set([0, startMinutes, endMinutes]).sorted()
                .compactMap { calendar.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: day) }
                .first { $0 > date && isActive(at: $0, calendar: calendar) != isActiveNow }
            if let change { return change }
        }
        return nil
    }
}
