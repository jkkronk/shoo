import AVFoundation
import SwiftUI

/// Settings' "What to watch": which touches count, and which camera looks for them.
struct WatchSection: View {
    @ObservedObject var settings: AppSettings
    @State private var cameras: [DeviceSelector.Choice] = []

    /// Vision sees a hand at the mouth; it can't tell biting nails from biting lips, so they
    /// share a switch.
    private static let mouth: GestureMask = [.nailBiting, .lipBiting]
    private static let nose: GestureMask = [.nosePicking]

    var body: some View {
        Section("What to watch") {
            gestureToggle("Hand at the mouth", detail: "Biting nails or lips.", gestures: Self.mouth)
            gestureToggle("Hand at the nose", detail: "Picking or rubbing.", gestures: Self.nose)
            Picker("Camera", selection: $settings.preferredCameraID) {
                Text("Automatic").tag(String?.none)
                ForEach(cameras) { camera in
                    Text(camera.name).tag(Optional(camera.id))
                }
                if let missing = missingCameraID {
                    Text("Not connected").tag(Optional(missing))
                }
            }
        }
        .onAppear { cameras = DeviceSelector.choices() }
        .onReceive(NotificationCenter.default.publisher(for: .AVCaptureDeviceWasConnected)) { _ in
            cameras = DeviceSelector.choices()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVCaptureDeviceWasDisconnected)) { _ in
            cameras = DeviceSelector.choices()
        }
    }

    /// The picked camera when it's unplugged: a picker needs an entry for its selection, and
    /// Shoo keeps the choice for when the camera is back.
    private var missingCameraID: String? {
        settings.preferredCameraID.flatMap { id in cameras.contains { $0.id == id } ? nil : id }
    }

    private func gestureToggle(
        _ title: LocalizedStringKey, detail: LocalizedStringKey, gestures: GestureMask
    ) -> some View {
        let isOn = !settings.watchedGestures.isDisjoint(with: gestures)
        // With neither there would be nothing to watch for, so the last one can't be turned off.
        let others = Self.mouth.union(Self.nose).subtracting(gestures)
        let isLast = isOn && settings.watchedGestures.isDisjoint(with: others)
        return Toggle(isOn: Binding(
            get: { isOn },
            set: { isOn in
                if isOn {
                    settings.watchedGestures.formUnion(gestures)
                } else {
                    settings.watchedGestures.subtract(gestures)
                }
            }
        )) {
            Text(title)
            Text(detail)
        }
        .disabled(isLast)
    }
}
