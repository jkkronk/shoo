# Architecture

Shoo is a small, single-process macOS menu-bar app. It captures webcam frames, runs on-device Vision requests, works out whether a fingertip is at the mouth or nose, and shows a short reminder if it stays there.

## Pipeline

```
Camera (AVCaptureSession)
  │  up to 12 frames a second
  ▼
CameraController       drops extra frames, downscales the rest into an owned buffer
  │  CVPixelBuffer + orientation
  ▼
HandFaceDetector       runs the steps below on its own serial queue (5 fps while idle)
  ├─ VisionFrameAnalyzer   hand pose first, then face landmarks → plain geometry
  └─ DetectionPipeline     holds the last face briefly, then runs:
       ├─ FaceGeometry       mouth and lower-nose targets
       ├─ ProximityAnalyzer  nearest fingertip distance in face widths
       └─ GestureDetector    smoothing, time-based dwell and hysteresis
  │  DetectionResult: none, mouthContact or noseContact
  ▼
AlertManager           state machine: idle, cooldown, snooze, pause, escalation
  │  present(level:)
  ▼
AlertPresenter         overlay, sound, notification and VoiceOver
```

Everything inside `DetectionPipeline` (from `FaceGeometry` to `GestureDetector`), plus `AlertManager`, is plain logic with no camera, Vision or AppKit code, so it can be tested without hardware.

## Modules

### App

- `ShooApp` is the entry point. It declares a `MenuBarExtra` and a `Settings` scene.
- `AppState` owns the camera, detector and alerts, wires them together, and holds the on/off state the menu shows (`AppState+WatchState.swift` derives `effectiveState` and the menu-bar icon). The app uses one instance, `AppState.shared`; tests create their own.
- `ShooAppDelegate` handles launching:
  - **First run:** opens onboarding in an AppKit window. SwiftUI can't open one at that point, because no view exists yet to provide `openWindow`.
  - **Later launches:** resumes watching if "Start watching on launch" is on and camera access is already granted.
  - **Opening Shoo again while it runs:** brings its window forward, or opens Settings.

Shoo has no Dock icon (`LSUIElement`). While onboarding or Settings is open, it switches to the `.regular` activation policy so the window can take focus, then back to `.accessory` once none of those windows is visible.

### Camera

- `CameraController` owns the `AVCaptureSession`. The session runs only while watching is on, access is granted, it's within active hours, and nothing has paused or snoozed it, so the green camera light is a true indicator.
- `PowerCoordinator` pauses capture when the screen locks, the display or Mac sleeps, or the Mac is critically hot. In Low Power Mode or under serious heat it halves the frame rate to 6.
- `DeviceSelector` picks the camera chosen in Settings, or falls back to the first one Shoo remembered, then the system default, then the built-in camera (skipping Desk View).
- `FrameSource` is the protocol in front of the camera. Tests use a mock.

### Detection

See [`docs/DETECTION.md`](DETECTION.md) for the scoring details, thresholds and measurements.

- `VisionFrameAnalyzer` runs `VNDetectHumanHandPoseRequest` first (up to two hands) and only runs `VNDetectFaceLandmarksRequest` (largest face) when a hand is in view.
- `DetectionPipeline` holds the last known face for 1.5 s (since a hand at the mouth can hide it), masks disabled gestures, and feeds the pure steps below.
- `ProximityAnalyzer` scores each frame from 0 to 1 from the nearest fingertip's distance to the mouth and lower-nose targets, measured in face widths.
- `GestureDetector` smooths those scores and requires contact to add up to the dwell time (in seconds, not frames) before declaring a gesture, with a lower exit threshold so it doesn't flicker.
- `DetectorConfig` turns the Sensitivity slider and watched gestures into the contact distance, dwell time and region masks used above.
- `HandFaceDetector` keeps only the newest waiting frame so a slow Mac never builds up a backlog, and throttles to 5 frames a second when no hand has been seen recently.

### Alerting

- `AlertManager` decides when to remind. It fires as soon as `GestureDetector` reports contact, then keeps quiet for the cooldown. If the hand is still there after that, it reminds again, and once two reminders have been ignored it holds the overlay a little longer.
- `AlertPresenter` sends a reminder to each channel that is switched on.
- `OverlayController` shows the reminder in borderless panels, on every display or only the one with the pointer. They float above full-screen apps, never take focus, respect Reduce Motion, and are left out of screen capture where macOS supports it.
- `CatchStatsStore` keeps the number of reminders per day (up to 90 days) for today's count and the seven-day chart in the menu.

### Models, Views and Support

- `AppSettings` stores preferences in `UserDefaults`. It is versioned: when you add or rename a key, bump `currentSchemaVersion` and add a migration step.
- `MenuBarView` follows `AppState.effectiveState`, which combines camera access, snooze, active hours and errors into one value, and renders `WeekChart` for the last seven days.
- `SettingsView` is a single page, including `WatchSection` (watched gestures and camera choice) and `ActiveHoursSection` (the `ActiveSchedule` days and hours). `OnboardingView` has four steps: welcome, privacy, camera access and done. Only the camera step can trigger the system's camera prompt.
- `Support` holds logging, launch at login, links into System Settings, and version information.

## Threading

- Frames arrive on the camera's serial queue. They are downscaled there, because the original buffer is only valid until the callback returns.
- Detection runs on its own serial queue, and only that queue touches detector state.
- `AppState`, alerts and all UI run on the main actor.

## Why Vision

Apple's Vision framework runs on the device, needs no bundled model or third-party code, and keeps the privacy story simple: there is nothing to send anywhere, and the app has no network entitlement to send it with.
