import AVFoundation
import AppKit
import Foundation

/// `SigmaFlow --tinyasr-check AUDIO... [--language ta] [--phrases "Priya|Northwind"] [--dictionary]
///  [--live] [--beam 4] [--threads N] [--manifest M.jsonl --out OUT.jsonl]`
///
/// Runs `TinyASREngine` on files exactly as a hold does (start, 0.1 s buffers through `feed`,
/// `finish`) and prints the text and timings, so TinyASR can be tested from the staged bundle
/// without a microphone. Run it from the staged bundle: models.json ships inside it, and a pack
/// that isn't here yet downloads through `ModelLibrary` as in the app.
///
/// - `--language`: a code from models.json (`ta`, `hi`, `hi-Deva`, `th`). Without it, a
///   manifest line's `lang`, else the saved setting or the automatic pick.
/// - `--phrases`: context words, `|` between them; a manifest line's `phrases` array adds its
///   own. `--dictionary` uses the saved Dictionary instead, as a hold does. Neither: none.
/// - `--live`: also runs the live pass, fed at real time (slow on purpose), and reports it;
///   `--live-full-cpu` runs it without the library's low-CPU mode, which the app uses.
/// - `--manifest`: JSON Lines with `id`, `audio`, `lang`; writes `{"id","hyp",...}` lines to
///   `--out`, which `score_common.py` reads.
/// - `--threads`: overrides the performance-core count, to measure.
enum TinyASRCheck {
    @MainActor
    static func runIfRequested() -> Bool {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--tinyasr-check") else { return false }
        NSApp.setActivationPolicy(.accessory)
        func value(_ flag: String) -> String? {
            guard let at = args.firstIndex(of: flag), at + 1 < args.count else { return nil }
            return args[at + 1]
        }
        let files = args[(index + 1)...].prefix { !$0.hasPrefix("--") }.map { $0 }
        Task { @MainActor in
            await run(
                files: files, language: value("--language"), phrases: value("--phrases"),
                dictionary: args.contains("--dictionary"), live: args.contains("--live"),
                lowCPU: !args.contains("--live-full-cpu"),
                beam: UInt32(value("--beam") ?? "") ?? 4, threads: Int(value("--threads") ?? ""),
                manifest: value("--manifest"), out: value("--out"))
            exit(0)
        }
        return true
    }

    private struct Item {
        let id: String
        let audio: String
        let lang: String?
        let phrases: [String]
        let extra: [String: Any]
    }

    @MainActor
    private static func run(
        files: [String], language: String?, phrases: String?, dictionary: Bool, live: Bool, lowCPU: Bool,
        beam: UInt32, threads: Int?, manifest: String?, out: String?
    ) async {
        guard let catalog = TinyASRCatalog.shared else {
            print("tinyasr check: no models.json in this bundle; run it from the staged SigmaFlow.app")
            return
        }
        var items = files.map { Item(id: URL(fileURLWithPath: $0).lastPathComponent, audio: $0, lang: nil, phrases: [], extra: [:]) }
        if let manifest, let text = try? String(contentsOfFile: manifest, encoding: .utf8) {
            for line in text.split(separator: "\n") where !line.isEmpty && !line.hasPrefix("#") {
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let audio = object["audio"] as? String else { continue }
                items.append(Item(
                    id: object["id"] as? String ?? audio, audio: audio, lang: object["lang"] as? String,
                    phrases: object["phrases"] as? [String] ?? [], extra: object))
            }
        }
        let common = phrases.map { $0.split(separator: "|").map(String.init) } ?? []
        let saved = dictionary ? TinyASRText.phrases(from: DictionaryStore.shared.entries) : []

        var lines: [String] = []
        var audioTotal = 0.0
        var finals: [Double] = []
        var loaded: Set<String> = []
        let cpuBefore = cpuSeconds()
        for item in items {
            let code = language ?? item.lang
            let choice = code.flatMap { TinyASRLanguage.choice(code: $0, catalog: catalog) } ?? TinyASRLanguage.current(catalog: catalog)
            guard let choice else {
                print("\(item.id): no TinyASR language for \(code ?? "the setting")")
                continue
            }
            guard let pcm = readAudio(item.audio) else {
                print("\(item.id): can\u{2019}t read \(item.audio)")
                continue
            }
            do {
                try await ModelLibrary.shared.prepareTinyASR(choice)
                if let threads, !loaded.contains(choice.pack) {
                    // Swapped in before the engine asks, so the store hands this copy out.
                    _ = try await TinyASRModelStore.shared.replace(choice: choice, threads: threads)
                }
                if !loaded.contains(choice.pack) {
                    let models = try await TinyASRModelStore.shared.models(for: choice)
                    loaded.insert(choice.pack)
                    print("loaded \(choice.pack) in \(String(format: "%.2f", models.loadSeconds)) s, \(models.threads) threads")
                }
            } catch {
                print("\(item.id): \(error.localizedDescription)")
                continue
            }

            let terms = saved + common + item.phrases
            let engine = TinyASREngine(options: .init(choice: choice, phrases: terms, live: live, liveLowCPU: lowCPU, beam: beam))
            var liveTexts: [String] = []
            do {
                let stream = try await engine.start()
                let collector = Task { () -> [String] in
                    var texts: [String] = []
                    for try await chunk in stream where !chunk.isFinal { texts.append(chunk.text) }
                    return texts
                }
                let step = 1_600
                var at = 0
                while at < pcm.count {
                    let count = min(step, pcm.count - at)
                    if let chunk = chunk(pcm[at..<(at + count)]) { await engine.feed(chunk) }
                    at += count
                    if live { try? await Task.sleep(for: .milliseconds(100)) }
                }
                let released = Date()
                await engine.finish()
                let finalMs = Date().timeIntervalSince(released) * 1000
                liveTexts = (try? await collector.value) ?? []
                let result = await engine.lastFinal
                let stats = await engine.liveStats
                let seconds = Double(pcm.count) / 16_000
                audioTotal += seconds
                finals.append(finalMs)
                let hyp = result?.text ?? ""
                var line: [String: Any] = [
                    "id": item.id, "hyp": hyp, "lang": choice.code, "pack": choice.pack,
                    "audio_sec": seconds, "final_ms": finalMs, "proc_sec": (result?.seconds ?? 0),
                    "phrases": terms.count,
                ]
                if let stats {
                    line["live_updates"] = liveTexts.count
                    line["live_last"] = liveTexts.last ?? ""
                    line["live_first_word_s"] = stats.firstWordAt ?? -1
                    line["live_push_ms_mean"] = stats.pushes > 0 ? stats.pushSeconds / Double(stats.pushes) * 1000 : 0
                    line["live_push_ms_max"] = stats.slowestPush * 1000
                    line["live_restarts"] = stats.restarts
                    line["live_dropped_s"] = Double(stats.dropped) / 16_000
                }
                if let ref = item.extra["ref"] { line["ref"] = ref }
                let data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
                lines.append(String(decoding: data, as: UTF8.self))
                if out == nil || items.count <= 3 {
                    print("\(item.id) [\(choice.code)] \(String(format: "%.1f", seconds)) s audio, final pass \(Int(finalMs)) ms")
                    if let stats {
                        print("  live: \(liveTexts.count) updates, first word at \(String(format: "%.2f", stats.firstWordAt ?? -1)) s, push mean \(String(format: "%.0f", stats.pushes > 0 ? stats.pushSeconds / Double(stats.pushes) * 1000 : 0)) ms, max \(Int(stats.slowestPush * 1000)) ms, \(stats.restarts) restarts")
                        print("  live text: \(liveTexts.last ?? "")")
                    }
                    print("  \(hyp)")
                }
            } catch {
                print("\(item.id): \(error.localizedDescription)")
            }
        }
        if let out {
            try? (lines.joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        let cpu = cpuSeconds() - cpuBefore
        let sorted = finals.sorted()
        func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p + 0.5))] }
        print(String(
            format: "tinyasr check: %d clips, %.1f s audio, final pass mean %.0f ms, p50 %.0f, p90 %.0f, max %.0f; CPU %.1f s (%.1f%% of a core per audio second); peak memory %.0f MB",
            finals.count, audioTotal, finals.isEmpty ? 0 : finals.reduce(0, +) / Double(finals.count), pct(0.5), pct(0.9),
            sorted.last ?? 0, cpu, audioTotal > 0 ? cpu / audioTotal * 100 : 0, peakMegabytes()))
    }

    /// 16 kHz mono float, from anything AVFoundation reads.
    private static func readAudio(_ path: String) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: input)) != nil else { return nil }
        if file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1,
           file.processingFormat.commonFormat == .pcmFormatFloat32, let data = input.floatChannelData {
            return Array(UnsafeBufferPointer(start: data[0], count: Int(input.frameLength)))
        }
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target) else { return nil }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * 16_000 / file.processingFormat.sampleRate) + 1_024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let source = input
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if given { status.pointee = .endOfStream; return nil }
            given = true
            status.pointee = .haveData
            return source
        }
        guard error == nil, let data = output.floatChannelData else { return nil }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }

    private static func chunk(_ slice: ArraySlice<Float>) -> AudioChunk? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(slice.count)),
              let data = buffer.floatChannelData else { return nil }
        slice.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: slice.count) }
        buffer.frameLength = AVAudioFrameCount(slice.count)
        return AudioChunk(buffer: buffer)
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    /// The process's high-water mark (`ru_maxrss`, bytes on macOS).
    private static func peakMegabytes() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_048_576
    }
}
