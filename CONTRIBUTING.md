# Contributing to Shoo

Thanks for helping people keep their hands off their faces.

- **Found a bug or have an idea?** [Open an issue](https://github.com/jkkronk/shoo/issues/new/choose).
- **Want to change something?** Small fixes can go straight to a pull request. For anything bigger, open an issue first so nobody does the work twice.

## What Shoo promises

The [privacy policy](https://jkkronk.github.io/shoo/privacy.html) makes these promises, so every change has to keep them:

- No network access. The camera is the only device entitlement.
- No photos, video or sound are ever saved.
- No analytics and no third-party code in the app.

Shoo is also a reminder, not a treatment. Please keep medical claims out of the app, the website and the docs.

## Setup

You need a Mac with Xcode 26 or later. The app itself runs on macOS 14 and up.

```sh
git clone https://github.com/jkkronk/shoo.git
cd shoo
make bootstrap   # installs XcodeGen, SwiftLint and xcbeautify with Homebrew
open Shoo.xcodeproj
```

To run Shoo from Xcode, choose your own team under **Signing & Capabilities**, and leave that change out of your commit.

| Command | What it does |
|---|---|
| `make build` | Builds without signing |
| `make test` | Runs the unit tests |
| `make lint` | Runs SwiftLint in strict mode |
| `make ci` | Lint, build, tests and coverage, like CI |
| `make hooks` | Lints staged Swift files before each commit |

`project.yml` is the source of truth for the Xcode project. After adding, moving or removing files, run `make generate` and commit the updated project.

## Making changes

- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) explains how the parts fit together.
- Detection and reminder logic is separate from the camera and the UI, so it can be tested without either. Changes there should come with tests in `ShooTests/`.
- If you change what Shoo does with the camera or what it stores, update `site/privacy.html` and `Shoo/Views/PrivacyPolicyView.swift` too.
- The website in `site/` is plain HTML, CSS and JavaScript with no build step. Preview it with `python3 -m http.server -d site`.

## Pull requests

Keep each one to a single topic, say how you tested it, and add a screenshot or recording if it changes something people see. CI has to pass before merging.

By contributing, you agree that your work is released under the [MIT License](LICENSE).
