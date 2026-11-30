import AVFoundation
import AppKit

/// A developer aid: `SigmaFlow --notes-check AUDIO` plays a recording into the live notes
/// transcriber at the speed it was spoken, as the microphone would, and prints every time a
/// line changes language on the card (English, held as Tamil, Tamil), then the lines as the
/// card ends with them. Runs instead of the app; nothing is saved. AUDIO must be 16 kHz mono,
/// as a conversation's .m4a is. Run it from the staged bundle: LanguageCheck ships inside it.
@MainActor
enum NotesCheck {
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--notes-check"), index + 1 < args.count else { return false }
        NSApp.setActivationPolicy(.accessory)
        let url = URL(fileURLWithPath: args[index + 1])
        Task { await run(url) }
        return true
    }

    private static func run(_ url: URL) async {
        guard let file = try? AVAudioFile(forReading: url),
              file.processingFormat.sampleRate == Double(TamilSpeech.sampleRate),
              file.processingFormat.channelCount == 1 else {
            print("notes check: needs a 16 kHz mono recording")
            exit(1)
        }
        let seen = Seen()
        let transcriber = NotesTranscriber { lines, revision in
            Task { @MainActor in seen.update(lines, revision) }
        }
        do { try await transcriber.prepare() } catch {
            print("notes check: models: \(error.localizedDescription)")
            exit(1)
        }
        let format = file.processingFormat
        let step = AVAudioFrameCount(format.sampleRate / 10)
        let clock = ContinuousClock.now
        var fed: Double = 0
        while file.framePosition < file.length {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: step),
                  (try? file.read(into: buffer, frameCount: step)) != nil, buffer.frameLength > 0 else { break }
            await transcriber.feed(AudioChunk(buffer: buffer))
            fed += Double(buffer.frameLength) / format.sampleRate
            // At the pace it was spoken: the early check and the models run while it plays.
            try? await Task.sleep(until: clock + .seconds(fed))
        }
        let final = await transcriber.finish()
        print("\nnotes check: the card at the end")
        for line in final {
            print("  \(MeetingNaming.clock(line.start))  \(label(line.language))  \(line.text.prefix(90))")
        }
        exit(0)
    }

    private static func label(_ language: NoteLine.Language) -> String {
        switch language {
        case .english: return "english"
        case .tamilPending: return "HELD AS TAMIL"
        case .tamil: return "tamil"
        }
    }

    /// Keeps the newest revision only (decisions finish out of order) and prints changes.
    @MainActor
    private final class Seen {
        var revision = 0
        var languages: [Int: NoteLine.Language] = [:]
        let started = Date()

        func update(_ lines: [NoteLine], _ newRevision: Int) {
            guard newRevision > revision else { return }
            revision = newRevision
            for line in lines where languages[line.id] != line.language {
                if languages[line.id] != nil || line.language != .english {
                    let at = String(format: "%5.1f s", Date().timeIntervalSince(started))
                    print("\(at)  line \(MeetingNaming.clock(line.start)): \(NotesCheck.label(line.language))  \(line.text.prefix(70))")
                }
                languages[line.id] = line.language
            }
        }
    }
}
