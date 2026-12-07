import Foundation

/// Whether Apple's on-device model can be used as a backup. Frij's AI features
/// use Gemini first; the on-device model only takes over when Gemini fails.
@MainActor
enum AIModelChoice {
    static var onDeviceAvailable: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return OnDeviceBrain.isAvailable && !forceCloud
    }

    /// Debug builds only: launch with `-FrijForceCloudAssistant YES` to turn the
    /// on-device backup off and test Gemini on its own.
    private static var forceCloud: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "FrijForceCloudAssistant")
        #else
        false
        #endif
    }
}
