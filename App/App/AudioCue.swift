import AudioToolbox

/// Audible cues, because the screen is hard to see while lying under it.
enum AudioCue {
    static func tick() { AudioServicesPlaySystemSound(1057) }
    static func done() { AudioServicesPlaySystemSound(1025) }
}
