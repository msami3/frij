import Foundation

/// Decides which language model Frij's AI features use, so the voice assistant and
/// the Food tab always agree: Apple's on-device model when this device supports
/// Apple Intelligence, otherwise Gemini through Firebase AI Logic.
@MainActor
enum AIModelChoice {
    static var usesOnDevice: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return OnDeviceBrain.isAvailable && !forceCloud
    }

    /// Debug builds only: launch with `-FrijForceCloudAssistant YES` to test the
    /// Gemini path on a device that has Apple Intelligence.
    private static var forceCloud: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "FrijForceCloudAssistant")
        #else
        false
        #endif
    }
}
