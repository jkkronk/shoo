<h1>
  <a href="https://jkkronk.github.io/shoo/"><img src="art/readme/hero.svg" width="100%" alt="Shoo: please don’t touch the face. The two Os are eyes above a nose and red lips, watching a blue hand creep in from the corner."></a>
</h1>

Shoo is a macOS menu-bar app that watches through your webcam and tells you to **stop** when your fingers reach your mouth or nose: nail-biting, nose-poking and other unconscious habits.

It all happens **on your Mac**, using Apple's Vision framework. No video, frames or data ever leave it.

**[Mac App Store](https://apps.apple.com/app/id6822772523)** · [Website](https://jkkronk.github.io/shoo/) · [Privacy policy](https://jkkronk.github.io/shoo/privacy.html) · [Support](https://jkkronk.github.io/shoo/support.html)

## What counts

<p><img src="art/readme/gallery.svg" width="100%" alt="Three framed pictures with a verdict under each. A woman biting four fingernails: Busted! The Scream, hands on both cheeks: Not a word. The Thinker, chin resting on a hand: Carry on."></p>

Shoo minds two things: your mouth and your nose. Fingers in either get a reminder. Hands on your cheeks are fine, and it knows a resting chin and mostly lets it be.

## How it works

<p><img src="art/readme/detector.svg" width="100%" alt="On the left, what Shoo sees: the outline of a face with boxes around the nose and mouth, and a hand drawn as connected dots reaching the mouth, whose box has turned red. On the right, the reminder that follows: Gotcha! Step away from the face. Snooze or Dismiss."></p>

Up to twelve times a second, Shoo finds your face and hands, measures how far your fingertips are from your mouth and nose, and throws the picture away. If they linger, a reminder appears.

```
Camera (AVCaptureSession)
   → CameraController        downscales each frame into an owned buffer on the session queue
   → HandFaceDetector        Vision: face landmarks + hand pose (21 landmarks)
   → ProximityAnalyzer       pure logic: fingertip proximity to mouth/nose regions
   → GestureDetector         temporal smoothing + hysteresis → DetectionResult
   → AlertManager            state machine: debounce + cooldown + escalation
   → OverlayController        centered "Seen it!" overlay, auto-dismisses
```

The menu-bar UI lets you enable/disable watching, tune sensitivity and cooldown, and launch at login.

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) and [`docs/PRIVACY.md`](docs/PRIVACY.md) for details.

## Requirements

- macOS 14.0 or later
- Xcode 26 or later (CI builds with Xcode 26.6; the committed project uses `objectVersion = 77`)
- A built-in or external webcam

## Download

<a href="https://apps.apple.com/app/id6822772523"><img src="art/readme/keyboard.svg" width="100%" alt="Get Shoo, free, on the Mac App Store. Two blue hands rest on a keyboard, where hands belong."></a>

**[Get Shoo free on the Mac App Store](https://apps.apple.com/app/id6822772523)** (listed as *Shoo: Hands Off Your Face*).
That's the easiest way: it's signed, reviewed by Apple, and updates automatically.

### Unsigned GitHub build

Prefer not to use the App Store? Grab the latest zipped `.app` from the
[**Releases**](../../releases) page, unzip it, and move **Shoo.app** to `/Applications`.
Install either this or the App Store version, not both (they share a bundle ID).

This build is **not** notarized. It runs on-device inside the same macOS sandbox (the app's
only entitlement is camera access), but Gatekeeper will block the first launch. To open it:

- Click **Done** in the dialog, then open **System Settings → Privacy & Security**, scroll to
  Security, and click **Open Anyway** next to the message about Shoo. Launch again and confirm, **or**
- clear the quarantine flag in Terminal and it launches without any dialog:

  ```sh
  xattr -dr com.apple.quarantine /Applications/Shoo.app
  ```

On macOS 14 and earlier, right-click **Shoo.app** → **Open** → **Open** also works.

Prefer to build it yourself? See **Build & run** below.

## Build & run

The Xcode project is committed, so the simplest path is:

```sh
open Shoo.xcodeproj
```

Then select the **Shoo** scheme and run (⌘R).

Alternatively, regenerate the project from its spec ([`project.yml`](project.yml)) with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
bash scripts/bootstrap.sh   # installs xcodegen if needed, then `xcodegen generate`
```

Command-line build and test:

```sh
xcodebuild -project Shoo.xcodeproj -scheme Shoo build
xcodebuild -project Shoo.xcodeproj -scheme Shoo test
```

On first run, macOS will ask for **camera permission** — this is expected and required for the app to function.

## Project layout

```
Shoo/            App, Camera, Detection, Alerting, Views, Models, Support
ShooTests/       Unit tests for the pure detection logic
project.yml      XcodeGen spec (source of truth for the Xcode project)
scripts/         bootstrap / tooling
docs/            Architecture & privacy notes
art/             App icon master & README artwork
site/            Static marketing site, privacy policy & support page (GitHub Pages)
```

## Roadmap

- [x] Real hand-to-face detection (face landmarks + hand pose, mouth/nose regions)
- [x] False-positive mitigation (chin-rest penalty, temporal hysteresis)
- [x] App icon & menu-bar glyph

Open issues and improvements are tracked in [`docs/AUDIT.md`](docs/AUDIT.md).

## Privacy

<p><img src="art/readme/signs.svg" width="100%" alt="Four round signs: no camera, no telephone, no guest book, and a blue face with wide open eyes."></p>

- **No photography.** No pictures, video or sound are ever saved. Each frame is looked at in memory and dropped.
- **No phone calls.** Shoo has no network permission, so macOS won't let it send anything to anyone.
- **No guest book.** No account, no email, no analytics. Your settings and a daily count stay in the app's own folder.
- **Do look closely.** The source is all here, with no third-party code in it.

Shoo is camera-only and offline by design. It never records, stores, or transmits imagery. See the hosted [privacy policy](https://jkkronk.github.io/shoo/privacy.html) or [`docs/PRIVACY.md`](docs/PRIVACY.md).

## License

Shoo is released under the [MIT License](LICENSE).

Shoo is a product of Milly Lab.
