/// A server replay has no live codec hint. Its audio endpoint may deliver
/// samples after the video writer starts, even with the speaker off.
public enum ClipAudio {
    public static func needsTrack(directAudio: Bool, liveAudio: Bool, serverPath: String?) -> Bool {
        directAudio || liveAudio || serverPath?.hasPrefix("/play/") == true
    }
}
