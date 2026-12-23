# Architecture

Shoo is a small, single-process macOS menu-bar app. It captures webcam frames, runs two on-device Vision requests on each one, works out whether a fingertip is at the mouth or nose, and shows a short reminder if it stays there.

## Pipeline

```
Camera (AVCaptureSession)
  │  up to 12 frames a second
  ▼
CameraController       drops extra frames, downscales the rest into an owned buffer
  │  CVPixelBuffer + orientation
  ▼
HandFaceDetector       runs the steps below on its own serial queue
  ├─ VisionFrameAnalyzer   face landmarks + hand pose → plain geometry
  ├─ FaceGeometry          mouth box, nose box and chin band
  ├─ ProximityAnalyzer     how close the fingertips are, for this frame
  └─ GestureDetector       smoothing, sustain and hysteresis over time
  │  DetectionResult: none, mouthContact or noseContact
  ▼
AlertManager           state machine: arming, cooldown, snooze, pause, escalation
  │  present(level:)
  ▼
AlertPresenter         overlay, sound, notification and VoiceOver
```

Everything from `FaceGeometry` to `GestureDetector`, plus `AlertManager`, is plain logic with no camera, Vision or AppKit code, so it can be tested without hardware.

## Modules

### App

- `ShooApp` is the entry point. It declares a `MenuBarExtra` and a `Settings` scene.
- `AppState` owns the camera, detector and alerts, wires them together, and holds the on/off state the menu shows. The app uses one instance, `AppState.shared`; tests create their own.
- `ShooAppDelegate` handles launching:
  - **First run:** opens onboarding in an AppKit window. SwiftUI can't open one at that point, because no view exists yet to provide `openWindow`.
  - **Later launches:** resumes watching if "Start watching on launch" is on and camera access is already granted.
  - **Opening Shoo again while it runs:** brings its window forward, or opens Settings.

Shoo has no Dock icon (`LSUIElement`). While onboarding or Settings is open, it switches to the `.regular` activation policy so the window can take focus, then back to `.accessory` once none of those windows is visible.

### Camera

- `CameraController` owns the `AVCaptureSession`. The session runs only while watching is on, access is granted and nothing has paused it, so the green camera light is a true indicator.
- `PowerCoordinator` pauses capture when the screen locks, the display or Mac sleeps, or the Mac is critically hot. In Low Power Mode or under serious heat it halves the frame rate to 6.
- `DeviceSelector` picks the last-used camera, then the system default, then the built-in one.
- `FrameSource` is the protocol in front of the camera. Tests use a mock.

### Detection

- `VisionFrameAnalyzer` runs `VNDetectFaceLandmarksRequest` and `VNDetectHumanHandPoseRequest` and returns plain geometry. It keeps the largest face and up to two hands.
- `ProximityAnalyzer` scores each frame from 0 to 1 for the mouth and the nose. Fingers resting on the chin, outside the mouth box, count for less.
- `GestureDetector` smooths those scores. A gesture starts after several frames above one threshold and ends below a lower one, so it doesn't flicker.
- `DetectorConfig` turns the Sensitivity slider into the numbers used above.
- `HandFaceDetector` keeps only the newest waiting frame, so a slow Mac never builds up a backlog.

### Alerting

- `AlertManager` decides when to remind. It waits for three positive results, then keeps quiet for the cooldown. If the hand is still there after that, it reminds again, and once two reminders have been ignored it holds the overlay a little longer.
- `AlertPresenter` sends a reminder to each channel that is switched on.
- `OverlayController` shows the reminder in borderless panels, on every display or only the one with the pointer. They float above full-screen apps, never take focus, respect Reduce Motion, and are left out of screen capture where macOS supports it.
- `CatchStatsStore` keeps the number of reminders per day.

### Models, Views and Support

- `AppSettings` stores preferences in `UserDefaults`. It is versioned: when you add or rename a key, bump `currentSchemaVersion` and add a migration step.
- `MenuBarView` follows `AppState.effectiveState`, which combines camera access, snooze, schedule and errors into one value.
- `SettingsView` is a single page. `OnboardingView` has four steps: welcome, privacy, camera access and done. Only the camera step can trigger the system's camera prompt.
- `ActiveSchedule` (active hours) is unfinished. It has no controls in Settings, and it only changes what the menu shows; it doesn't pause the camera or the reminders.
- The watched-gesture mask does reach the detector, but has no controls in Settings either.
- `Support` holds logging, launch at login, links into System Settings, and version information.

## Threading

- Frames arrive on the camera's serial queue. They are downscaled there, because the original buffer is only valid until the callback returns.
- Detection runs on its own serial queue, and only that queue touches detector state.
- `AppState`, alerts and all UI run on the main actor.

## Why Vision

Apple's Vision framework runs on the device, needs no bundled model or third-party code, and keeps the privacy story simple: there is nothing to send anywhere, and the app has no network entitlement to send it with.
