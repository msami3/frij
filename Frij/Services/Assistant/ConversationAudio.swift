import AVFoundation

/// The one audio setup for a voice conversation, shared by listening and speaking
/// so they can't disagree about where sound goes.
enum ConversationAudio {
    /// Play-and-record mode, so the app can listen and talk in the same conversation.
    ///
    /// - `.allowBluetoothA2DP`: replies play in Bluetooth headphones (AirPods) at full
    ///   quality. Without it, play-and-record mode sends audio to the phone speaker.
    ///   The iPhone's own mic does the listening; routing the mic through AirPods
    ///   (`.allowBluetoothHFP`) would drop the headphones to low-quality call audio.
    /// - `.defaultToSpeaker`: with no headphones, use the loud speaker, not the earpiece.
    /// - `.duckOthers`: lower music or podcasts while the conversation is open.
    static func activate() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.allowBluetoothA2DP, .defaultToSpeaker, .duckOthers]
        )
        try session.setActive(true, options: .notifyOthersOnDeactivation)
    }

    static func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
