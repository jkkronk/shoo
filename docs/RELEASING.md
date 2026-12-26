# Releasing

For maintainers. Releases go to the Mac App Store, with a zipped build on GitHub for people who prefer that.

## App Store

You need Xcode 26 or later, signed in to the developer account for the team in `project.yml`. The `make bump` step also needs fastlane (`bundle install`).

1. Set `MARKETING_VERSION` in `project.yml` for a new version, then run `make bump`. Every upload needs a higher build number.
2. Run `make archive`. It exports a signed package to `build/export` and prints its entitlements, signatures, category and privacy manifest.
3. Check that the only entitlements are `app-sandbox` and `device.camera`.
4. Run `make release` to archive and upload. The build appears under TestFlight in App Store Connect after a few minutes.
5. Install the TestFlight build and go through the checklist below, then submit it for review.

To upload without signing in to Xcode, set the App Store Connect API key variables described at the top of [`scripts/release.sh`](../scripts/release.sh). Never commit the key.

### Checklist

The unit tests don't cover launching or windows, so check these by hand on a clean macOS user account:

- [ ] Onboarding opens by itself on first launch
- [ ] The camera prompt appears only at the camera step, with its explanation
- [ ] Holding a fingertip at your lips brings up a reminder
- [ ] The reminder's Snooze and Dismiss buttons work
- [ ] Turning on notifications triggers the system prompt
- [ ] Launch at login and "Start watching on launch" work after a restart
- [ ] Opening Shoo again while it runs brings up a window
- [ ] No Dock icon is left once its windows are closed
- [ ] CPU and energy use look reasonable after an hour of watching

`tccutil reset Camera io.github.jkkronk.shoo` resets the camera permission between runs.

## GitHub build

`make package` builds `build/Shoo-<version>.zip`, signed ad hoc and not notarized. It prints the `gh release create` command to publish it. Mention the App Store version in the release notes.

## Website

`site/` is published to GitHub Pages by [`pages.yml`](../.github/workflows/pages.yml) whenever it changes on `master`.

If a release changes what Shoo does with the camera or what it stores, update the privacy policy first: `site/privacy.html` and the short version in `Shoo/Views/PrivacyPolicyView.swift`.
