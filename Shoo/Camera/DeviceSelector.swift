import AVFoundation

/// Builds an `AVCaptureDevice.DiscoverySession` and ranks the available cameras so
/// ``CameraController`` always picks a sensible default and survives hot-swaps.
///
/// Ranking preference:
///  1. The device picked in Settings, if it's connected.
///  2. The remembered device (the first one Shoo ever used), if it's connected.
///  3. The system default (`AVCaptureDevice.default(for: .video)`), if discovered.
///  4. The first built-in wide-angle camera.
///  5. The first available device.
/// `.deskViewCamera` (overhead desk view — wrong framing) is skipped unless it is the
/// only device available.
enum DeviceSelector {
    /// `UserDefaults` key holding the remembered device's `uniqueID`.
    static let storedDeviceIDKey = "cameraDeviceID"

    /// The camera automatic selection sticks to, so it's stable across launches.
    static var rememberedID: String? { UserDefaults.standard.string(forKey: storedDeviceIDKey) }

    /// Remember the camera on first use only. Overwriting it on every start would make a
    /// fallback permanent: unplug the usual webcam once, and Shoo would forget it and never
    /// switch back when it returns.
    static func rememberIfFirst(_ id: String) {
        guard rememberedID == nil else { return }
        UserDefaults.standard.set(id, forKey: storedDeviceIDKey)
    }

    /// A camera as listed in Settings' picker.
    struct Choice: Identifiable, Hashable {
        let id: String
        let name: String
    }

    /// Cameras to offer in Settings. Desk View is left out: it films the desk, not the face.
    static func choices() -> [Choice] {
        availableDevices().filter { !isDeskView($0) }
            .map { Choice(id: $0.uniqueID, name: $0.localizedName) }
    }

    /// The camera device types we are willing to use, guarding cases that may be
    /// unavailable on older toolchains/hardware.
    static var discoveryDeviceTypes: [AVCaptureDevice.DeviceType] {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
        if #available(macOS 14.0, *) {
            types.append(.continuityCamera)
            types.append(.deskViewCamera)
        }
        return types
    }

    /// All currently-discoverable video devices.
    static func availableDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: discoveryDeviceTypes,
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    /// Lightweight descriptor so the ranking core is unit-testable — `AVCaptureDevice`
    /// cannot be constructed in tests.
    struct CameraDescriptor: Equatable {
        let uniqueID: String
        let isDeskView: Bool
        let isBuiltInWideAngle: Bool
    }

    /// Pure ranking core implementing the preference order documented above.
    static func rank(
        preferredID: String?,
        rememberedID: String? = nil,
        systemDefaultID: String?,
        devices: [CameraDescriptor]
    ) -> CameraDescriptor? {
        guard !devices.isEmpty else { return nil }

        // Prefer non-deskView devices for face/hand framing.
        let usable = devices.filter { !$0.isDeskView }
        let pool = usable.isEmpty ? devices : usable

        // 1–3. The first of these that is connected: picked, remembered, system default.
        for id in [preferredID, rememberedID, systemDefaultID].compactMap({ $0 }) {
            if let match = pool.first(where: { $0.uniqueID == id }) { return match }
        }

        // 4–5. First built-in wide-angle camera, else the first available.
        return pool.first { $0.isBuiltInWideAngle } ?? pool.first
    }

    /// Picks the best device, honoring the camera picked in Settings and the remembered one.
    /// Returns `nil` when no usable camera exists. Thin AVFoundation shim over ``rank``.
    static func selectDevice(
        preferredID: String?,
        rememberedID: String?,
        devices: [AVCaptureDevice] = availableDevices()
    ) -> AVCaptureDevice? {
        let descriptors = devices.map {
            CameraDescriptor(
                uniqueID: $0.uniqueID,
                isDeskView: isDeskView($0),
                isBuiltInWideAngle: $0.deviceType == .builtInWideAngleCamera)
        }
        let chosen = rank(
            preferredID: preferredID,
            rememberedID: rememberedID,
            systemDefaultID: AVCaptureDevice.default(for: .video)?.uniqueID,
            devices: descriptors)
        return chosen.flatMap { pick in devices.first { $0.uniqueID == pick.uniqueID } }
    }

    private static func isDeskView(_ device: AVCaptureDevice) -> Bool {
        if #available(macOS 14.0, *) {
            return device.deviceType == .deskViewCamera
        }
        return false
    }
}
