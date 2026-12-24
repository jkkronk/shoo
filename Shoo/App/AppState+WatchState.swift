import Foundation

/// What the menu bar item and its popover show, derived from ``AppState``'s inputs.
extension AppState {
    /// A single, menu-friendly summary computed from camera status, watch intent, snooze, and
    /// the active-hours schedule.
    enum WatchState: Equatable {
        case watching
        case paused
        case snoozed(until: Date)
        case needsPermission
        case permissionDenied
        case noCamera
        case cameraError(reason: String)
        case outsideSchedule
    }

    /// The state the menu renders. Permission problems take precedence, then hard camera
    /// errors, then snooze, then the schedule, then watch intent. Keeping `.failed`/
    /// `.interrupted` here means the popover label/dot agree with `menuBarSymbolName`.
    var effectiveState: WatchState {
        switch cameraStatus {
        case .notDetermined:
            return .needsPermission
        case .denied, .restricted:
            return .permissionDenied
        case .authorized:
            break
        }
        switch sessionState {
        case .noDevice:
            return .noCamera
        case .failed(let message):
            return .cameraError(reason: message)
        case .interrupted(let reason):
            return .cameraError(reason: reason)
        default:
            break
        }
        if let until = snoozeUntil, isSnoozed {
            return .snoozed(until: until)
        }
        if !isWithinActiveHours {
            return .outsideSchedule
        }
        return isWatching ? .watching : .paused
    }

    /// SF Symbol shown in the menu bar; reflects the current session state.
    var menuBarSymbolName: String {
        switch sessionState {
        case .running: return "hand.raised.fill"
        case .pausedAuto: return "hand.raised.slash"
        case .noPermission, .noDevice, .failed, .interrupted: return "exclamationmark.triangle"
        case .idle, .starting: return "hand.raised.slash"
        }
    }
}
