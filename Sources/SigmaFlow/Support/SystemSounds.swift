import AudioToolbox
import Foundation

/// The ticks that mark the start and end of a recording.
///
/// macOS ships a set of short system sounds and every one of them is already on disk, so
/// there is nothing to bundle and nothing to license. The list is read from the system
/// rather than hardcoded, so a new macOS release that adds or drops a sound is handled
/// without a code change; the known set is only a fallback if that read ever fails.
enum SystemSounds {
    /// The stored value that means "stay quiet for this event".
    static let silent = "None"

    /// Every system sound available on this Mac, alphabetical, with silence first.
    static var available: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/System/Library/Sounds"))?
            .compactMap { name -> String? in
                let url = URL(fileURLWithPath: name)
                guard url.pathExtension == "aiff" else { return nil }
                return url.deletingPathExtension().lastPathComponent
            }
            .sorted()

        return [silent] + (names?.isEmpty == false ? names! : fallback)
    }

    /// Shipped with every macOS release for many years. Used only if the directory read
    /// fails, so the picker is never empty.
    private static let fallback = [
        "Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero",
        "Morse", "Ping", "Pop", "Purr", "Sosumi", "Submarine", "Tink",
    ]

    /// Plays a sound by name. Silence and unknown names are no-ops rather than errors:
    /// a sound that vanished in a macOS update should not break dictation.
    ///
    /// **Through the system's sound player, never `NSSound`** (9 Dec 2026). `NSSound` plays
    /// from SigmaFlow's own process, and with AirPods as the output macOS opened them in call
    /// mode for it: every press and every release dropped the music to call quality and the
    /// chime waited for the link. Measured with AirPods: `NSSound` asked for call mode 3 times
    /// in 3, `AudioServicesPlaySystemSound` 0 in 4, both heard in the AirPods. It plays at the
    /// alert volume, on the device System Settings plays sound effects through.
    static func play(_ name: String) {
        guard name != silent, !name.isEmpty, let id = soundID(name) else { return }
        AudioServicesPlaySystemSound(id)
    }

    /// One registered sound per name, made on first use and kept: registering reads the file.
    nonisolated(unsafe) private static var registered: [String: SystemSoundID] = [:]
    private static let registeredLock = NSLock()

    private static func soundID(_ name: String) -> SystemSoundID? {
        registeredLock.lock(); defer { registeredLock.unlock() }
        if let id = registered[name] { return id }
        let url = URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var id: SystemSoundID = 0
        guard AudioServicesCreateSystemSoundID(url as CFURL, &id) == noErr else { return nil }
        registered[name] = id
        return id
    }

    @MainActor
    static func playStart() {
        guard Settings.shared.soundEnabled else { return }
        play(Settings.shared.startSound)
    }

    @MainActor
    static func playStop() {
        guard Settings.shared.soundEnabled else { return }
        play(Settings.shared.stopSound)
    }
}
