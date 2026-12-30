# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Read AGENTS.md first

[AGENTS.md](AGENTS.md) is the hard-won list of "things that look like bugs and are not" —
TCC/code-signing behaviour, the iCloud build race, `MainActor.assumeIsolated`. Don't
rediscover any of it. This file
covers commands, current architecture, and the places the prose docs have drifted.

## Commands

```bash
make            # = make app: build, assemble .app, sign, verify
make build      # swift build only
make run        # build + bundle + launch from the staging dir
make install    # build + bundle + copy to /Applications + launch  ← the normal loop
make dmg        # Release build → SigmaFlow.dmg at the repo root
make release    # a release every copy updates to by itself (see Updates below)
make clean
```

`make build` passes `--build-system native` on purpose. Xcode 27.2 (Swift 6.4.2) arrived on
this Mac on 8 Nov 2026 and is now the selected toolchain; its default Swift Build compiles
MLX's `.metal` files and fails without Xcode's separate Metal Toolchain. The native system
never touches them, which is how every build before then worked (under Command Line Tools).
SwiftPM warns that the flag is deprecated; when it goes, select Command Line Tools for the build
or let Swift Build compile MLX's kernels with the Metal Toolchain.

**The Metal Toolchain is on this Mac since 30 Nov 2026** (`xcodebuild -downloadComponent
MetalToolchain`, 27B47, 839 MB, system-wide). `make app` uses it for one file only: it compiles
`Shaders/LiquidMetal.metal` (the silver update badge, see Updates) with `xcrun metal` and
`metallib` into `Contents/Resources/LiquidMetal.metallib`, 15 KB. It is a build tool: people
running SigmaFlow download nothing, the compiled file ships inside the app. The shader sits
outside `Sources` so SwiftPM never sees it. A Mac without the toolchain still builds; the step
warns and the badge is a still white pill.

`Update SigmaFlow.command` at the repo root is `make install` for double-clicking from Finder;
it is how Gokul rebuilds after Claude commits a change. Keep it working when the Makefile
targets change.

**Always build through `make`, never bare `swift build`.** The Makefile redirects the
scratch path and the bundle staging dir to `~/Library/Caches/SigmaFlowBuild`. This tree is
under `~/Desktop`, which is file-provider synced; the sync engine mutates files mid-compile
("input file was modified during the build") and stamps `com.apple.FinderInfo` onto bundle
contents faster than `codesign` will tolerate. If you must call `swift build` directly, pass
`--scratch-path "$HOME/Library/Caches/SigmaFlowBuild/scratch"`.

Tests:

```bash
swift test --filter VectorTests                          # the dictionary test vectors
```

`swift test` needs a real Xcode for the swift-testing `Testing` module. Until 8 Nov 2026 this
machine had only `/Library/Developer/CommandLineTools`, so it failed locally with `no such
module 'Testing'`; with Xcode 27.2 it runs (16 Nov 2026) as `swift test --scratch-path
"$HOME/Library/Caches/SigmaFlowBuild/scratch-tests" --build-system native --filter VectorTests`. CI (`.github/workflows/macos.yml`,
macos-26, since mlx-swift needs Swift 6.3) selects the newest Xcode and is the actual gate. The app target itself builds
fine locally; it's only the test target that needs Xcode.

CI runs `swift test --filter VectorTests` and nothing else on macOS — the app target needs
macOS 26 + Speech, which the runner image lacks. `SigmaFlowDictionary` is a separate,
platform-neutral target precisely so the contract can be tested anywhere.

The benchmark under [bench/](bench/) is its own SwiftPM package; `cd bench && swift run bench …`.

## Architecture

One utterance, end to end, all in [Core/DictationController.swift](Sources/SigmaFlow/Core/DictationController.swift)
(the state machine and the only file that knows the whole flow):

```
HotkeyMonitor (CGEventTap)                     Settings.shared (@Observable, UserDefaults)
      │ press/release/esc/style-key                   │ read per-utterance, not cached
      ▼                                               ▼
DictationController  ── state: idle → starting → listening → finishing → idle
      │
      ├─► AudioCapture ─ AsyncStream<AudioChunk> ─► single drain task ─► TranscriptionEngine
      │                                                                      │
      │                                                          TranscriptionChunk (full text,
      │                                                          not a delta) → HUD
      ▼
 on release:  TextFormatter (rule-based | FoundationModels) → DefaultStyle → DictionaryCorrector
                                                                                   │
                                                                       SnippetStore.expand → RunLog
                                                                        │
                                                                  TextInjector → focused app
```

Load-bearing invariants, all with a failure mode that is silent rather than loud:

- **Audio ordering is explicit.** One `AsyncStream` drained by one task. A `Task` per buffer
  compiles, runs, and produces word-salad transcripts.
- **`runGeneration` is the cancellation token.** Every async tail re-checks it before
  touching shared state, so an abandoned run (Esc, tap fragment, watchdog) can't clobber the
  session that replaced it. Add the guard to any new async tail.
- **Watchdog on `.finishing`** — `min(180, max(30, audioSeconds * 3))`, then abandon with a
  visible reason. A hung batch model must never own the screen forever.
- **The microphone is opened by device, never through the default input** (20 Dec 2026,
  `Core/MicrophoneInput.swift`). Dictation (`AudioCapture`) and meetings and notes
  (`MeetingRecorder`) record through Core Audio's HAL output unit (AUHAL), told its device
  before it is initialized. AVAudioEngine is gone from capture (`MeetingPlayer` still plays
  through one): its input node is built on the system's default input first, so with AirPods
  as the default every press switched them to call mode for 0.4 s, and its idle node followed
  the default and held them in call mode for minutes or hours after they connected, every
  app's sound at call quality (8 of 8 switches in three days, each right after SigmaFlow's
  `CADefaultDeviceAggregate`). Never open a mic through AVAudioEngine's `inputNode` again.
  Two things that look like bugs: the render callback sets `frameLength` before reading
  `mutableAudioBufferList` once (each read resets its byte sizes from `frameLength`, and 0
  fails the render with -50); and the stopped input is **kept** between runs on its one device
  (`isReusable`), because a newly built one inside the app sends 0.85 to 2.3 s of exact zeros
  before sound while a kept one starts in 0.15 to 0.28 s (measured with `--mic-check`; a bare
  process started fresh ones in 0.13 s). A kept, stopped input holds only its own device and
  shows no recording indicator. The real-time callback gathers 0.1 s chunks and hands them on
  a serial queue, where conversion, the level and the meeting's file writes run, in order.
  `SigmaFlow --mic-check SECONDS FOLDER` (start it with `open -n -a` on the staged bundle, so
  the app's mic grant applies) records three dictation presses and a meeting with the saved
  setting and writes what each heard to FOLDER/report.txt; coreaudiod's `reqDeviceType: tsco`
  lines around it say whether AirPods left A2DP.
- **A device change reopens the microphone** (26 Nov 2026). AirPods connecting used to stop
  AVAudioEngine, and nothing restarted it, so a 100 s dictation reached the model as nothing
  and was saved as a blank row. `MicrophoneInput.onDeviceChange` says when the device went
  away, changed its rate, or the system's input changed; `AudioCapture` and `MeetingRecorder`
  reopen on a new input (the recorder fills the gap with silence to keep the meeting's clock),
  and skip a new system input that leaves `MicrophoneDevices.captureDevice`'s pick the same
  (AirPods connecting while the Mac's mic records: no gap). `DictationController.watchMicrophone`
  reopens once after 2 s with no buffers, then ends the run with what was heard and says so
  (Figma O1.17). An empty result
  after cleanup is never saved (O1.16); a dictation with nowhere to type (`focus() == .notText`)
  is copied and the overlay says where it is (O1.15). Errors now keep the panel up. Those
  two notices read MIC STOPPED and NOTHING HEARD, not ERROR (`DictationController.notice`),
  and no message shows the timer or the meter. **A mic that won't start gets a second try**
  (5 Dec 2026): after AirPods reconnected, every press failed with "avfaudio error 35" until
  a relaunch. A failed start or reopen now builds a new input and tries once more; failing
  again reads MIC DIDN'T START (`AudioCapture.StartFailure`). `MeetingRecorder` (meetings and
  live notes) does the same; notes that can't open their mic say MIC DIDN'T START on the
  dictation overlay (`showOutsideNotice`, never over a running dictation).
  **Automatic skips a Bluetooth mic** (8 Dec 2026): with AirPods as the system input, every
  press waited 0.5 to 1.4 s for macOS to put them in call mode while coreaudiod sent silence,
  and short holds read NOTHING HEARD. The Microphone setting's first item is now Automatic:
  `MicrophoneDevices.captureUID` picks the Mac's own mic while the system input is Bluetooth,
  at every open, for dictation, meetings and notes; a mic picked by name always wins. Every
  dictation logs at notice level what the mic sent (`AudioCapture.Report`: device, peak,
  average, first sound). 3 s of exact digital silence (under -100 dBFS, which no real mic
  sends) rebuilds the capture on a new input once, 15 s in a meeting; a run that was all
  digital silence reads MIC SENT NOTHING, not NOTHING HEARD.
- **`endDictation` refuses re-entry while `.finishing`.** `.finishing` counts as active; the
  window is seconds wide (batch transcription + up to 4s of LLM cleanup) and a second press
  would paste the same utterance twice.
- **The dictionary runs last and unconditionally**, after cleanup, even when cleanup is off.
  Engine biasing only shifts odds; `DictionaryCorrector` is the pass that guarantees.
  The overlay shows the dictionary live too (`shownTranscript`, 5 Nov 2026): the raw
  `transcript` still feeds the pipeline, so cleanup and style see what the engine heard.
- **The default style runs before the dictionary**, never after. `Formatting/DefaultStyle.swift`
  (Formal / Casual / the third tile) touches only capitals and punctuation; running it after the
  dictionary would lowercase the names the dictionary just guaranteed. It is skipped when
  cleanup is Off ("typed exactly as heard").
- **Snippets expand after the dictionary**, never before. A trigger the engine mishears gets
  rescued by a correction first ("my work e mail" → "my work email"), and only then matches.
  Swapping the order makes every snippet hostage to the engine hearing its trigger perfectly.
- **`CorrectionLearner` adds when the bar ends; Not now is the only way to stop it.**
  Decided 10 Oct 2026, reversing the September ask-first design (docs/DESIGN-SPEC.md §3,
  "The HUD"). Silence is yes, and that is bearable only because four guardrails hold: the
  bar freezes while the pointer is on the card, the added rule shows ADDED with an Undo for
  two seconds, learned rules carry the LEARNED tag in the Dictionary, and Delete all learned
  (faint, at the Dictionary card's foot on the right like every page's delete, only while there are any) clears them in
  one go. Since 30 Nov 2026 (Gokul: "it would have been a disaster") it stops at
  `DeleteQuestionView` and then offers Undo in that footer for `DS.Motion.undoHold`, as
  Meetings does, putting each rule back in its old place. Do not remove any of the four. If repeated undoing shows up, the default is
  wrong, not the timer. Both clocks, the bar and the expiry, are one piece of state on the
  notice's model so the card never flips while the bar shows time left.
- **The saved transcript follows the user's edits** (17 Oct 2026, Gokul: "capture the
  corrected transcript only"). The learner's watch on the field also runs with learning
  off, for 60 s; each settled edit replaces that run's `text` in `runs.jsonl` with what now
  stands in the dictation's place, rewording included. Nothing in between is kept, only
  the latest. It gives up, leaving the last good text, when the text around the dictation
  changes, the dictation is emptied or mostly gone, or much more was typed than said.
  In a browser with SigmaFlow's extension the extension reads the box (`BrowserField`, see
  Browser extension below); fields nothing can read (Electron, a browser without it) keep
  the text as typed, and a power-mode send is never followed.
- **Nothing is injected when SigmaFlow is the front app** (`!NSApp.isActive`) — that's how
  you test without typing into your own window.
- **Hold to talk on Settings is a preview run** (`DictationController.isPreview`, drawn by
  `UI/OverlayChooser.swift`): the full pipeline, but the panel stays hidden, nothing is typed,
  nothing goes to `runs.jsonl`, and the result lands in `previewText` for the two overlay
  tiles. The push-to-talk key is deliberately not wired to the tiles (11 Oct 2026, Gokul):
  it would bring up the real overlay too, three on screen at once.
- **Power mode sends on release** (`Settings.powerMode`, Right ⌘ push-to-talk only): Right ⌥
  held with Right ⌘ at the moment of release means `TextInjector` presses Return after the
  text lands. The decision is taken in `endDictation` before the latch clears; the monitor
  reads Right ⌥ from the device-dependent bit on every `flagsChanged`, so the ⌘ release event
  already carries it. The Return is posted with no flags (Option-Return is a new line in chat
  apps). Hands-free and previews never send; a sent message is not watched by the learner.
  The overlay label reads REC IN POWER MODE while it holds, with the ordinary dot.
  **Pressing and lifting the two keys "together" is the normal case** (1 Dec 2026, Gokul: it
  sent about 6 times in 10). A Right ⌥ that was down during the hold and came up within
  `DS.Motion.powerReleaseGrace` (0.25 s) before Right ⌘ still sends; only a longer lead
  means paste. Each release logs its decision and reason at notice level, so it survives in
  `/usr/bin/log show`. **Never take a Right ⌘ pressed during Right ⌥'s first 0.3 s as Power
  mode** (tried and reverted the same day): a thumb holding Right ⌥ for Autowrite lands on
  Right ⌘ within that window, and Autowrite stopped working. Press Right ⌘ first.
- **`HUDPanel` must never become key** (`.nonactivatingPanel`, `canBecomeKey == false`). If
  it did, the target text field loses focus and there is nothing left to inject into.

### Hotkey grammar

`Core/HotkeyMonitor.swift`, a session `CGEventTap` (Accessibility required — `NSEvent`
global monitors can't discriminate left/right modifiers). Right ⌥ / Right ⌘ ride
`.flagsChanged` and match on the **device-dependent** NX_DEVICE\* raw masks, not
`CGEventFlags.maskAlternate`; the union mask makes a release invisible while the other-side
key is held. Custom combos ride keyDown/keyUp instead.

Hold = push-to-talk. Sub-300ms = a tap, discarded, and arms a 350ms double-tap window that
latches hands-free recording. Esc abandons. Option+1…5 are style shortcuts, dispatched
through `onStyleKey` and ignored while the mic is open. ⌃⌥M toggles a meeting recording
(`onMeetingKey`) — a separate pipeline from dictation, see Meetings below. ⌃⌥N opens and stops
live notes (`onNotesKey`), see Live notes. The Meetings page
shows the shortcut under Record meeting. The right-hand modifier that isn't push-to-talk
(`WriteKey`: Right ⌥, or Right ⌘ when Right ⌥ is push-to-talk) holds Autowrite open, see
below; down while push-to-talk is already held it is Power mode's companion instead.

### The two protocol seams

- `TranscriptionEngine` (actor) — `preferredInputFormat / start / feed / finish`.
  Implementations: `AppleSpeechEngine` (SpeechAnalyzer, macOS 26, no download),
  `ParakeetEngine` (FluidAudio/CoreML, batch), `UnifiedEngine` / `NemotronEngine` /
  `CohereEngine` in [ModelEngines.swift](Sources/SigmaFlow/Transcription/ModelEngines.swift),
  and `TinyASREngine` (see TinyASR below). Cohere has no language detection and decodes in the
  language it is told: `Settings.cohereLanguage` (exported), set by the same Language popup on
  its row ("All 14 come with it", nothing to download), unset meaning Automatic, the first of
  the Mac's preferred languages Cohere knows, else English (`CohereEngine.current`, which reads
  the key itself when the engine is made).
  `SpeechModelID` in [ModelCatalog.swift](Sources/SigmaFlow/Transcription/ModelCatalog.swift)
  is the catalog; `SpeechModelStores` maps a model to download / warm / engine; `ModelLibrary`
  owns on-disk state and download progress. Adding a model means touching exactly those three.
- `TextFormatter` — `RuleBasedFormatter` (deterministic, always the fallback) and
  `FoundationModelFormatter` (on-device LLM, gated by `Settings.smartCleanup`).

Engines are constructed **per utterance** from the current setting, so a picker change
applies on the next hold with no restart. Note `engineForCurrentSetting` is at file scope,
not a static on the `@MainActor` class, so it can be `@Sendable`.

The engine dictates the capture format: SpeechAnalyzer *crashes the process* on non-int16
input, so `preferredInputFormat` is asked before the mic opens, never assumed.

Compare mode (one recording replayed through every engine, results side by side) was removed
on 6 Sep 2026 as a feature nobody used past setup. Old `runs.jsonl` lines may still carry a
`group` key; the decoder ignores it. Don't rebuild it as a mode — if the question "which
model is faster?" comes back, answer it from the timings already in the run log.

### TinyASR

31 Dec 2026, dictation only (no meetings, no live notes yet). Telegram's TinyASR (Apache 2.0),
patched (two patches) and prebuilt in [Vendor/TinyASR](Vendor/TinyASR/README.md)
(`TinyASR.xcframework`, C API, module `CTinyASR`; `Tools/build-tinyasr.sh` rebuilds it, the
same bytes every run), is the catalog's eighth model,
`SpeechModelID.tinyASR`, on the Multilingual tab. Why: one 30 to 40 MB pack per language, and on
the 30 Dec 2026 evaluation it beat every engine SigmaFlow had in Hindi, Tamil, Bengali,
Malayalam, Thai, Indonesian, Malay, Persian, Urdu, Gujarati, Punjabi, Hebrew and Turkish, and
it writes the English words of Hindi-English and Tamil-English speech in English. It loses
English to Parakeet, so it is never the English pick. Code: `Transcription/TinyASREngine.swift`
(engine, live pass, final pass, text), `TinyASRPacks.swift` (catalog, language, download,
loaded model), `TinyASRCheck.swift`.

- **One language per recognition; it never guesses.** `Settings.tinyASRLanguage` holds a code
  from models.json's `by_language` (`ta`, `hi`, `hi-Deva`, `zh-Hans`), exported with the
  settings, and written by the Language popup on TinyASR's row (see the next point).
  Unset, it is Automatic: the first of `Locale.preferredLanguages` TinyASR has, else English
  (`TinyASRLanguage.current`, which reads `UserDefaults` itself, off the main actor, so
  `defaults write com.grj.sigmaflow tinyASRLanguage -string ta` switches the next hold).
  Hindi and Marathi default to plain `hi` / `mr`, which write English words in English
  (Hindi-English 40.2% WER; `hi-Deva` spells them in Devanagari and scored 76.6 in the
  30 Dec evaluation). Where two
  packs have a language: English `en-ru-uk` (7.3 against 9.0), Bengali `bn.tzf` (13.9 against
  15.6), Persian `en-fa` (as accurate as `fa.tzf`, twice as fast).
- **The Language popup** (31 Dec 2026, Paper Explorations, "Models: choosing TinyASR's
  language, three directions", 1A, Gokul's pick; UI/ModelsPage.swift). Under the row's facts:
  the popup, and beside it "SigmaFlow listens for Thai only". Its menu is AppKit's own
  (`MenuPopup` in Equipment.swift, since SwiftUI's `Menu` can't put a size at a line's right
  end): Automatic with the language it means today, then On this Mac, then Download with each
  pack's download size from models.json (the .gz, plus the voice detector if it is missing),
  names from `Locale` in the Mac's language. A pack holding several languages lists each, so
  Thai's pack puts Lao on this Mac too. Hindi, Marathi and Tamil read "Hindi and English":
  their plain codes write English words in English (`TinyASRLanguage.mixesEnglish`). Left out
  of the menu, still reachable by `defaults write`: Arabic's eleven regional codes, `hi-Deva`,
  `mr-Deva`, `ja-Hira`, `ja-Kana`, `uz-Latin-Russian` (`TinyASRLanguage.isHidden`); 78 lines,
  73 languages. **The setting changes only once the new pack is here and checked**: picking a
  language not on the Mac makes it `ModelLibrary.tinyASRSwitch`, the row shows "Download 32
  MB", then the progress line and its cross, and "Thai keeps working until Urdu is here";
  dictation keeps the old language meanwhile, so a picked language never makes a hold wait.
  A failed download shows the row's failure line and Try again. Picking a language already
  here, or any language while TinyASR is not in use and its current pack isn't here either,
  writes the setting at once. Delete stops a switch on its way. The facts' size is the
  current language's pack. `--show-language picked:fa|downloading:fa|failed:fa` draws those
  states with `--snapshot-dir`, downloading nothing.
- **Packs download on first need, through `ModelLibrary`** (`prepareTinyASR`), so the Models
  page shows the progress, from the revision pinned in models.json (bundled as
  `Contents/Resources/TinyASR/models.json`), into `Application Support/SigmaFlow/Models/TinyASR/
  <revision>/`: the served .gz and the unpacked file are both sha256-checked, and a file is
  put in place only once whole and checked. Only the language's pack and the 2 MB voice
  detector. Delete removes every pack. Measured: en-ru-uk (33 MB) in about 3 s.
- **Two passes per hold.** Live: a TinyASR session in the library's low-CPU mode, on its own
  queue, feeds the overlay (first words 0.4 s into speech on Tamil-English turns). Final: on release, the whole hold in file
  mode at beam 4 with the Dictionary's words as context; that text lands. File mode carries
  the blank-skip patch and the full context; the session has neither. Audio is kept in full
  before the live pass sees it, so nothing the live pass does can cost the final text a word.
- **Things that look like bugs.** The live pass is ended and restarted (its words kept as a
  fixed prefix) when it falls 2 s behind, a push takes over 1 s, or it has heard 30 s (15 s at
  a pause): the unpatched session on conversational Tamil once stalled 13.7 s on one push and
  grew to 4.6 GB, and here a 180 s Tamil hold peaked at 1.5 GB with 60 s caps, 756 MB with
  these, 412 MB with these in low-CPU mode. `.'` and `.'.` are cut after sentence ends for the Tamil-Telugu-Kannada-Malayalam
  pack (84 to 97 of 100 FLEURS outputs) and `。.` to `。` for Japanese; an apostrophe inside a
  word stays. A partial reaching the overlay after the final would replace it, so `close()`
  shuts the live pass under the lock it yields under, before the final is sent.
- **The Dictionary biases it, as phrases.** The final pass and the live session get up to 64
  Dictionary spellings, most recently useful first (`TinyASRText.phrases`, Apple's engine
  gets 40), through `tinyasr_file_set_context_phrases` / `tinyasr_session_set_context_phrases`,
  which SigmaFlow's second patch adds to the C API (Vendor/TinyASR,
  `c-api-context-phrases.patch`). Upstream's limits hold: 64 phrases, each 2 to 12 tokens, only
  at beam 2 or more. Don't go back to `tinyasr_*_set_context`: its free-text extractor drops
  any word with a virama (्, ்), nearly every Hindi and Tamil word, and rescued nothing there.
  With phrases, 10 terms per language rescued 5 of the 9 missed (Tamil 8 to 10 of 10, Hindi 6 to
  7, English 7 to 9), lost none, and wrote no term into 30 other clips each, WER unchanged.
- **It links beside FluidAudio because the vendored library is prelinked.** Both are Rust
  static libraries and both carry the unmangled `_rust_eh_personality`; `Tools/build-tinyasr.sh`
  prelinks each slice (`ld -r -exported_symbols_list`, `macos`, `ios`, `ios-simulator`) so only
  `_tinyasr_*` and `_tinylid_*` stay global. A rebuild without that step breaks the Mac link,
  `swift test` and CI with a duplicate symbol.
- **Threads**: the performance cores, at most 4 (`TinyASRModels.defaultThreads`), one count
  for both passes. Final pass on 30 FLEURS Tamil clips (14 s average): 465 ms at 1 thread, 198
  at 4, 202 at 6, the same text at every count. Live, at 4 threads, costs about 0.75 of a core
  on read speech in low-CPU mode (0.9 without it, 0.5 at 1 thread) and 0.9 on a 180 s Tamil
  conversation (1.4 without it, when it also fell behind: 237 of the 355 words shown, against
  350 in low-CPU mode).
- **Measured** with `--tinyasr-check` from the staged bundle, 31 Dec 2026, Mac loaded by other
  work: FLEURS 100 clips each, Tamil 31.7% WER (the unpatched library 27.8: the patch's
  fallback costs read Tamil, as the vendor README says), Hindi 9.1 (`hi-Deva`) and 10.6 (`hi`),
  Thai 9.3% CER, Indonesian 5.3; Tamil-English turns 53.4 (the app's meeting routing 68.2),
  Hindi-English 40.2. Final pass after release: mean 108 to 303 ms per language on 12 to 14 s
  clips, 74 to 173 ms on 5 to 7 s turns, 4.2 s for a 180 s hold. Peak memory 290 to 380 MB
  for the whole check process, about 100 to 170 MB of it TinyASR.
- `SigmaFlow --tinyasr-check AUDIO... [--language ta] [--phrases "a|b"] [--dictionary] [--live
  [--live-full-cpu]] [--threads N] [--manifest M.jsonl --out OUT.jsonl]` runs the engine on files as
  a hold does and prints text and timings; `--out` lines read by the eval's `score_common.py`.
  Run it from the staged bundle (models.json ships inside it); a missing pack downloads.

### Media pausing

`Core/MediaPauser.swift` + `Sources/SigmaFlowMediaHost/MediaHost.c`. MediaRemote refuses
unentitled processes since macOS 15.4, so the query and the pause/play commands run inside
`/usr/bin/perl`, which loads the C dylib from `Contents/Frameworks`. One process per command,
one-word protocol (`status` / `pause` / `play`), documented in the C file. AGENTS.md has the why.

### Styles

[Styles/](Sources/SigmaFlow/Styles/) — a named prompt + composable `StyleRule` toggles +
few-shot examples of the user's own writing, bound to Option+1…5. `SelectionRewriter` reads
the selection by synthesizing ⌘C (there is no cross-app "read selection" API), watching the
pasteboard's `changeCount` rather than its contents, then pastes the rewrite back and
restores what was there. `StyleRewriting` has four backends (`StyleEngineChoice`): Apple
FoundationModels on-device, the Anthropic API, OpenRouter's free-model router
(`openrouter/free`, never a paid model), or the person's own model on this Mac (`.local`,
below). Every call goes through `Support/CloudTextClient.swift`, the cloud ones with the
user's own key from `Styles/Keychain.swift`; an Anthropic key tied to a workspace also needs
the workspace ID stored beside it. 30s timeout (local: 90s quiet, 120s for the shortcut), and
on any failure the user's text is left untouched.
**Test key** (2 Dec 2026, Gokul): beside Save key for the key as typed, and on the engine's
summary row for the saved one, `KeyTest` (StylesPage.swift) sends `CloudTextClient.verify`'s
one tiny request and says what came back as what to do next: works, not accepted (copy it again
from the provider's keys page), no credit, busy, offline. A decline or an empty answer counts as
working: the key got in. Under Claude's key, a **Workspace ID** field (same day) for keys
Anthropic ties to a workspace, which it refuses without the `anthropic-workspace-id` header; it
was in the Keychain since September with no field to type it in, while the error pointed at one.
Saved with Save key (empty clears it); Test key sends the ID as typed
(`CloudCredentials.workspaceID`).

**Claude is one hard-coded model, `CloudTextClient.anthropicModel`** (`claude-sonnet-5-5` since
1.3.5, 1 Dec 2026). Anthropic retires models on a date and then answers 404: `claude-sonnet-4-5`
went on 30 Nov 2026 and every Claude style and Autowrite failed until 1.3.5, so check the
deprecations page when touching this and raise it before a retirement, not after. Sonnet 5.5
refuses `temperature` (the Claude bodies send none) and thinks unless told not to
(`thinking: between_tools`, so a rewrite doesn't wait for reasoning nobody sees). Its safety
checks can decline: `fallbacks: "default"` (beta `server-side-fallback-2026-07-01`) reruns cyber
and AI-model declines on Sonnet 5 in the same call; any other decline, even after some words,
is `CloudTextError.declined` and nothing is typed or pasted.

**Your own model** (12 Nov 2026, [docs/mockups/local-model.html](docs/mockups/local-model.html),
picks 1B 2A 3B 4A 5A; `Support/LocalModels.swift`). Ollama, LM Studio or any server speaking
the OpenAI chat format, as the engine for custom styles and Autowrite: no key, nothing in the
Keychain, the text goes to localhost only. The chooser is in two groups, On this Mac (Apple,
Your own model) and With your key (Claude, OpenRouter); the row looks at `localhost:11434` and
`localhost:1234` (`/api/tags`, `/v1/models`), lists every model in one popup under its server's
name, and Change takes any other address. Settings keeps `localModelServer`, `localModelAddress`
and `localModelName` (exported); `LocalModels.saved` reads the same keys off the main actor.

- **Ollama goes through its own `/api/chat`, never `/v1`.** Its OpenAI endpoint runs every
  model at 4,096 tokens (checked: `/api/ps` showed 4096) and drops the start of a longer
  prompt, which is where the instructions are. `/api/chat` takes `num_ctx`
  (`LocalModels.ollamaContext`, 16,384, the same on every call or Ollama reloads the model) and
  `think: false` (gemma4 thinks otherwise); a 400 about thinking is retried without it. Other
  servers get `/v1/chat/completions` and Apple's small limits (`WritePrompt.Limits.smallWindow`),
  since they run at whatever window the model was loaded with.
- **Nothing answering opens the app (3B):** a refused connection with Ollama or LM Studio on
  this Mac opens it hidden (LM Studio also gets `lms server start`), waits up to 20 s, and sends
  once more. Tested 12 Nov 2026 with Ollama stopped: opened, loaded and wrote in 7.8 s.
- **Autowrite gets the screen's words only (5A)**, never the screenshot, and Ollama's model is
  loaded (`LocalModels.warm`) when the write key counts, so the cold load (about 9 s for
  gemma4:e4b here) happens while you talk. A `<think>` block a model writes into its answer is
  held back (`ThinkingFilter`).
- `SigmaFlow --write-check "ASK" --engine local` writes with the saved model; run it from the
  staged bundle, since a bare binary reads another defaults domain and finds no model.
- **In Figma** (19 Nov 2026): the two-group chooser on 7.5 to 7.8, and Your own model's states
  as 7.15 to 7.18.

`Resources/ProviderMarks/` (Anthropic, OpenRouter, Apple) still ships, but no view draws the
marks any more (checked 28 Nov 2026): the Styles chooser names its engines in words. The Paper
file keeps them on its Imagery page in case they come back.

### Meetings

**Back on 13 Oct 2026, deliberately small** (Gokul: "do the simplest thing beautifully, then
make it better little by little"). Three things only: record a meeting, it is transcribed on
this Mac the moment you stop, and the audio and transcript sit together in a folder you can open
without the app. Spec: [docs/mockups/meetings-simple.html](docs/mockups/meetings-simple.html),
picks 1C 2A 3B 4A 5D 6A. Lenses, meeting types, automatic titles, a player and Sarvam were all
removed on purpose; each comes back only as its own ask (speaker names came back that way
on 14 Oct 2026, automatic titles on 16 Oct 2026). Don't add features
here "while you're in there".

It is a **second pipeline that shares nothing with dictation** — different capture, different
engine, different storage. Don't unify them: dictation is latency-bound and streaming, this is
throughput-bound and batch.

```
MeetingSession (page button / ⌃⌥M)  ─►  MeetingRecorder ─► staging .m4a (Application Support)
a file dropped on the page  ─►  MeetingImport (a copy, 16 kHz mono AAC) ─┘
                                              │ Stop: moved into the SigmaFlow folder
                                              ▼
MeetingLibrary.file ─► MeetingLibrary.transcribe (one at a time) ─► MeetingProcessor
      Parakeet V3, whole file, word timings ─► MeetingRouting (Tamil? see below) ─┐
      OfflineDiarizer, whole file  ───────────────────────────────────────────────┴─► words to speakers ─► rows ─► <name>.md
```

- **The folder is the record.** `~/SigmaFlow/Meetings/<yyyy>/<MM Month>/<name>/` holds
  `<name>.m4a` and `<name>.md` (plus `Photos/` and `Screens/` folders for live notes),
  nothing else, no database anywhere. `MeetingLibrary.reload()`
  rescans on page appear and app activation, so a Finder rename, move or delete is the app's
  rename, move or delete. The .md is parsed back for the page (`MeetingMarkdown`), so a hand
  edit shows up in the app too. Keep the format round-trippable.
- **The SigmaFlow folder lives in the home folder, not Documents**: Desktop and Documents sync
  to iCloud on Gokul's Mac, and meetings must not leave it unless the user moves the folder into
  a synced one. It is found by a bookmark (`Settings.sigmaFlowFolderBookmark`); when it cannot
  be found the app says so and asks (Find it), and never makes a new empty folder behind the
  user's back. Created on the first launch.
- **Record outside, move at Stop.** A synced folder must never see a growing file. A staged
  file left by a quit or crash is filed at the next launch (`recoverUnfiled`), with Try again.
- **Dropped recordings** (15 Oct 2026, [docs/mockups/meeting-drop-audio.html](docs/mockups/meeting-drop-audio.html),
  picks 1A 2B 3A 4B): any file AVFoundation can open (video too, sound only), dragged onto the
  list page, becomes a meeting dated the moment it was dropped, titled with the file's name,
  and transcribed like a recording. `MeetingImport` converts a **copy** into the recorder's
  exact format (`MeetingRecorder.fileSettings`), staged as `<uuid>.import.m4a` and moved in;
  the original is only read. Mono on purpose: a two-channel file reads as a call
  (`MeetingAudio.isTwoSided`) and would be split down the middle. Ogg and Opus can't be
  opened and say so. The drop target is left off in snapshot runs (the renderer paints it as
  its "unsupported" stand-in over the whole page).
- **Four ways in besides the drop** (28 Oct 2026, [docs/mockups/meeting-drop-discover.html](docs/mockups/meeting-drop-discover.html),
  picks 05 15 16 17 19; Figma 3.1 to 3.22, 3.7, 0.19): **Transcribe meeting** (Carbon `upload`; called Upload meeting until the 19 Nov 2026 copy audit) beside
  Record meeting opens a file picker into `MeetingLibrary.add(recordings:)`; the drop veil names
  the held file and its length, read off the system's drag pasteboard (`MeetingImport.dragged`);
  a file dropped on the **Dock icon** or opened with SigmaFlow (`CFBundleDocumentTypes`, audio and
  video at Alternate rank, so never the default app) and Finder's right-click **Transcribe with
  SigmaFlow** (an `NSServices` entry; `AppDelegate.transcribeRecordings`) both file it and bring
  Meetings forward, opening the window through `openMainWindow` if it was closed; and the first
  open ends on a Meetings step whose right tile takes a real drop. `make install` re-registers the
  app with Launch Services and refreshes the Services menu, or neither shows up. Where Finder lists
  the service (Quick Actions or Services) depends on macOS; a true Quick Action needs an app
  extension, which SwiftPM can't build.
- **Names**: `[ 13 Oct ] Tue 2.30 pm - 48 min`, English, en_US_POSIX; a rename keeps that and
  adds ` - <title>` (`MeetingNaming`). Renaming moves the folder, both files, and the .md's
  heading and Audio line. A title is edited in place (10 Dec 2026, Gokul: the row jumped): the
  pencil or a double click on the title opens it at its own spot, font and line, the stamp
  columns untouched. **Every edit in place looks the same** (pick 11D, same day, Paper
  Explorations "Double-click to edit: one look everywhere"; UI/TranscriptEditing.swift): the
  words get `editBox` (control fill, the focus ring's hairline, drawn outside them so nothing
  moves and the row keeps its height) and `EditActions` (Cancel, Save) beside them. In the list
  Cancel and Save stand where the call pill and Open transcript were, which keep their room; on
  the transcript they sit to the title's right (its pencil only: a double click there selects a
  word); a line has them under it; a speaker's chip becomes the box at its own size, with them
  after the last chip. Return or Save keeps it, Esc or Cancel puts it back; a click away saves a
  title (`InPlaceEdit.leave`) and leaves a speaker's name. The buttons never take the keyboard,
  or pressing Cancel would first save through the field losing focus. A new edit in place uses
  these three, not a field of its own.
- **The list draws a name in columns** (3 Dec 2026, Paper Explorations "Meetings list: names
  in columns", B; `MeetingName` and `NameColumns` in MeetingsPage.swift). As one line, the
  dashes and titles wandered row to row, and Geist Pixel's digits differ in width ("1" 7.4 pt,
  "4" 10.3), so spaces can't align them. Date and day sit left, time and length right, each
  column as wide as the widest of its kind in the **whole library** (measured with AppKit in
  `DS.Font.pixel` at `transcriptSize`), never only the rows on screen, so a search moves
  nothing. The stamp is in secondary ink, the title in ink and the only part that truncates.
  Display only: the folder keeps its name, and a name not in the app's shape is drawn as it
  stands. Meetings and Conversations both; the transcript header and the delete question
  still show the plain name.
- **Transcription is whole-file, then joined.** Parakeet V3 hears the entire recording once
  (disk-backed for long files) and returns word timings; FluidAudio's **offline** diarizer
  reads the whole file separately; each word goes to the voice talking at its midpoint. The
  earlier version sliced audio per speaker stretch and saved empty transcripts, and the live
  `DiarizerManager` merged the two main voices of a 115-minute meeting into one. Measured on
  this Mac: 115 min in about 100 s, about 1 GB peak.
- **The file is the recording.** `MeetingRecorder` streams straight to AAC 32 kbps @ 16 kHz
  mono, nothing buffered in memory. Same real-time-thread contract as `AudioCapture`: tap
  state sits behind `nonisolated(unsafe)` and is touched only there.
- **Speaker names** (14 Oct 2026, [docs/mockups/meeting-speaker-names.html](docs/mockups/meeting-speaker-names.html),
  picks 1B 2B 3B): the speakers sit in a row under the title; click one, type, Return renames
  every line of that speaker in the .md, an empty name goes back to its number. Names look the
  same as numbers. Two speakers given one name stay two: the `Speakers:` line is written at
  transcription and never recounted from labels.
- **The transcript can be changed by hand** (3 Dec 2026, Paper Explorations "Meeting transcript:
  fix words, speakers, summary", picks 1C 2A 3A; UI/TranscriptEditing.swift). A double click opens
  a line (`LineEditor`, Return saves, Esc cancels); when what changed was a word or two that are
  elsewhere in the meeting too (`TranscriptFixes`), "Change these to Pylot too?" lists every
  other place with **nothing ticked**, each with Play, and only the ticked ones change. A line's
  speaker is a menu of the meeting's speakers and New speaker (which raises the Speakers line).
  Everything goes into the .md row by row (`MeetingLibrary.change`, `MeetingMarkdown.changingRows`),
  every other byte left alone; search re-reads, a speaker move relearns voices. **The Dictionary
  never runs on meetings** (Gokul: "click" and "Cliq" both come up in one call), so nothing here
  changes a word by itself. Transcribe again now asks first (`AskFirstQuestion`): it replaces them.
  **Your changes** (5 Dec 2026, Paper Explorations, same page, 5.1 to 5.4; Gokul picked 5.4): a
  changed row keeps what was heard as a hidden note at the end of its cell,
  `<!-- heard: **Speaker 3:** … -->` (`MeetingLine.heard`, `MeetingMarkdown.heardOpen`), set on
  the first change and dropped when the line is brought back to it (`MeetingLine.replacing`, in
  `MeetingLibrary.change`, so every edit path gets it); a speaker rename renames inside notes too,
  and split halves carry none. The line shows a pencil at its right end (never beside the name:
  it read as the name edited); the pointer on it opens As heard under it, the differing words
  underlined, with Put back; Undo sits beside it for `undoHold` after a change; the player's
  track carries a mark at every changed line, which shows the line and plays from it. The MCP
  helper drops the note.
  **A line can be split in two** (3 Dec 2026, Gokul, from the archived 3B; Paper Explorations,
  "3 Split a line", two states): in the open line, a cursor put between two words by a click or
  an arrow key (not by typing) gets Split here over it (`CaretTracker` asks the field editor,
  since SwiftUI tells nothing about a text field's cursor). Both halves keep the speaker; the
  speaker menu moves the second. The .md keeps one time per row, so `MeetingLibrary.split`
  writes the second half at once at an estimate (its share of the words) and then
  `LineSplit.heardStart` hears the row's stretch again (Parakeet V3, IndicConformer for Tamil
  letters, never downloading it) and moves the row to its first word's time, refusing a match
  past the next row or too early to leave the first half time to be said.
  `SigmaFlow --split-check FOLDER [PAIRS]` joins neighbouring rows by different speakers and
  splits them back: 3 Dec 2026, 34 of 48 joins within 1 s across an English and a Tamil
  meeting, 9 left at the estimate, about 0.1 to 1.3 s each.
- **Summary** (3 Dec 2026, picks 4B, and 4A on a filmed meeting; Meetings/MeetingSummary.swift,
  UI/MeetingSummaryView.swift). Summarize sits beside Ask Claude until a meeting has one and never
  runs by itself. It uses the Styles page's engine (`SummaryWriter`); a transcript longer than the
  engine reads at once (Apple 6,000 characters, Ollama 30,000, OpenRouter 40,000, Claude 300,000)
  is noted piece by piece and the notes summarized; Apple refuses Tamil and says so. Once there is
  one, the bar carries Transcript and Summary tabs (left of the player, or over the lines beside a
  video), and Copy and Download turn into two icons for room. On the Summary tab the bar holds only
  the tabs and the player: Write again (Stop while it writes) and Copy are two icons level with the
  paragraph's first line at the measure's right edge (pick 5B, 10 Dec 2026), and each point's time
  is a plain `02:21` in a right-aligned column at that edge (6B; at the sentence's end the times
  zigzagged). Each point's time plays from there.
  It is kept in the .md as `## Summary`, a paragraph, `### Decided` / `### To do` / `### Worth
  knowing` with `- point [mm:ss]`, and `Written by Claude.`, above the table (`MeetingSummary.setting`
  / `inFile`; the MCP helper's `summaryBlock` reads the same and `read_recording` puts it first;
  keep the two in step). Transcribe again rewrites the .md, so the summary goes with it. Apple's
  model puts the answer on one line with `(02:21)` times, so `fromModel` reads headings anywhere and
  cuts points at each time; its summaries also misattribute (tested 3 Dec 2026). PRIVACY.md says a
  summary sends the transcript to Claude or OpenRouter only when Summarize is pressed.
  `SigmaFlow --summary-check FILE.md [--engine apple|claude|openRouter|local]` prints one.
- **Named voices are remembered, invisibly** (Gokul: a hidden feature, nothing in the UI).
  `VoiceMemory` keeps one voiceprint (the offline diarizer's cluster centroid) per named voice
  per meeting in `Application Support/SigmaFlow/voiceprints.json`, rebuilt for that meeting on
  every rename by diarizing its audio again and matching clusters to the renamed rows. Every
  transcription after that names a voice at cosine 0.72+ and 0.1 ahead of the next name.
  Measured on Gokul's recordings: same person a day apart 0.74 to 0.80, different people in one
  room 0.57 to 0.68, so the margin is thin; a missing name beats a wrong one. `voices.json`
  beside it belongs to the old Meetings page; don't touch it.
- **Open problem, raised by Gokul 14 Oct 2026**: lines tagged to the wrong speaker. One
  laptop mic in a room of five came out as two voices. No plan yet; bring it up when Meetings
  work resumes.
- **Play plays inside SigmaFlow** (`MeetingPlayer`, AVAudioPlayer). It used to hand the .m4a
  to the default app, which on Gokul's Mac is Music: sound with no window and nothing to stop
  it (16 Oct 2026). Never open audio with `NSWorkspace.open`. Since 3 Dec 2026 Play is not in
  the header (Gokul: away from what it plays): `PlayerControls` (UI/PlayerControls.swift), the
  player on linear.app copied from Gokul's screenshot, one row of white glyphs with nothing
  behind them (play or pause, sound, time played, a thin track with a hover line and its time,
  time left, speed, and on a video picture in picture and full screen), is the transcript bar
  of a meeting without video (Paper Explorations, "Meeting player", pick A) and sits on a
  filmed meeting's picture while the pointer is on it or it is paused; the pointer there is a
  plus. Leaving the transcript stops it and forgets the place; the speed and mute carry over.
  Every row shows a hand (`ClickArea(showsHand:)`, which sets it again after the text's I-beam). The line
  the sound is in is filled like a search moment and always scrolled into view. A click
  anywhere on a line plays from its time; a drag still selects words. That click is
  `ClickArea` (UI/PhotoPeek.swift), an app-wide mouse watcher, because selectable `Text`
  swallows the release and SwiftUI's tap gestures never hear it.
- **Deleting is hard to find on purpose** (16 Oct 2026, [docs/mockups/delete-recordings.html](docs/mockups/delete-recordings.html)
  round 2; Gokul: making delete easy is "a stupid product decision"). Faint text in the
  card's fixed footer, under the rows and never scrolled with them (18 Oct 2026), turns tick
  boxes on (Transcriptions too, which adds Select all and keeps Delete on every row); a transcript's delete sits in its card's fixed footer with the path (3 Dec 2026; it was after the last line, and Gokul only found it by scrolling to the end); a
  picture's is a faint bin on its hover view, which waits `DS.Motion.peekLinger` for the
  pointer. Nothing on rows, nothing near Play. Every delete stops at `DeleteQuestionView`
  (centred, Cancel is default for Return and Esc, Delete live after `deleteArm`). Files go
  to the Mac's Trash and Undo shows for `undoHold`. **The question says what leaves the
  Mac** (30 Nov 2026, Gokul: people don't know deleting here deletes the files there;
  Paper, SigmaFlow Explorations, "Delete question", option 3): what goes on the left (the
  pictures, a recording's icon, a stack, a quoted dictation, the words), and on the right
  what happens, a chip per kind of file with its size, the folder's path and the total.
  It says "Trash" since that day (reversing 16 Oct). Dictations and learned words are lines
  inside a file, so it says they don't go to the Trash and that Undo is the way back; the
  Dictionary's names `dictionary.txt` in Application Support on purpose (Gokul: full
  transparency). `DeleteFacts` works it out from the disk when the question opens; draw it
  with `--pages question/meeting` (meetings, conversation, picture, dictations, learned). A picture's
  delete edits only its mark out of the .md (`MeetingLibrary.removing`). A deleted meeting's
  voiceprints are set aside and restored by Undo.
- **Automatic titles** (16 Oct 2026, Gokul: apply it, four to six words).
  `MeetingTitler` asks Apple's on-device model once a transcript is written, then renames
  through `rename`, exactly like a typed title. Only a meeting still under its date name
  (`Meeting.hasDateName`, " 2" included) is named, checked again when the title comes back;
  a dropped file already has its file name as title. Tamil and English recordings go to
  Gemma 4 E2B instead (20 Oct 2026, pick 1A; Apple's model refuses Tamil), only when search
  has already downloaded it, after waiting like `PictureReader`: up to 40,000 characters in
  even pieces, an English title. The 29 minute Tamil conversation took 7 s, 1.5 GB.
  `SigmaFlow --title-check FOLDER` prints the title a recording would get, renaming nothing.
  For English, up to 3,000 words go in whole; longer ones are read in
  2,000-word pieces, one topic line each, then titled from the topics (Gokul asked for 30
  minute pieces; that is past the model's window). About 1 s per 1,000 words. No model,
  no title. `meeting(_:)` follows the rename so an open transcript stays open.
- **Open in Finder** (2 Dec 2026, Gokul: people didn't know the recordings sit in a folder of
  their own) is the first of the header's buttons on Meetings and Conversations, Carbon `folder`,
  and opens that page's folder itself. It stays while a recording runs; none while the folder
  can't be found. While a meeting records (or notes are open, on Conversations) the buttons after
  it stay in place, faded to `disabledOpacity` and doing nothing (pick 10A, 10 Dec 2026); hidden,
  they left Open in Finder floating mid-header. The key under them is not faded: meanwhile it
  stops what runs, so it reads "Press ⌃⌥M to stop" (or ⌃⌥N) at full strength (`ShortcutHint`,
  drawn over the words at rest so the buttons don't move). The header's buttons keep their words (`fixedSize`); the subtitle wraps.
- **The list's footer shows where the files are** (27 Oct 2026, [docs/mockups/meetings-folder-path.html](docs/mockups/meetings-folder-path.html),
  picks 1B 2C 3C 4B; Figma component Path bar): `PathBar` (UI/Equipment.swift), Home › SigmaFlow ›
  Meetings at the left, as faint as Delete, on Conversations too. Each part shows that folder
  selected in the one around it (`activateFileViewerSelecting`), so the last part opens the
  SigmaFlow folder with Meetings selected; Home opens Home. It stays while ticking and after a
  delete, the count moving beside the buttons; none while the folder can't be found.
  Transcriptions has the same, Home › SigmaFlow › Dictations (`RunLog.dictationsFolder`).
- **Progress and failures live only in memory.** After a relaunch, an .m4a with no .md beside
  it shows Try again.
- `--snapshot-dir … --pages meetings/transcript` draws the newest meeting's transcript.
- `SigmaFlow --transcribe-meeting AUDIO OUT.md [--language english|tamil]` transcribes a file
  exactly as Stop does and quits, instead of starting the app: no hotkeys, no call watching,
  no SigmaFlow folder. Safe to run beside the installed copy.

**Tamil** (13 Oct 2026, [docs/mockups/meeting-language.html](docs/mockups/meeting-language.html),
picks 1B 2B 3A 4B). Parakeet has no Tamil, so Tamil-English meetings came out as English
nonsense. Tested on a real 12-minute meeting against Whisper large-v3 (14 to 18 min, loops,
invents polite Tamil), Meta Omnilingual 1B (fast, drops letters; 3B swaps this Mac to a halt)
and Apple (no Tamil at all on this Mac); AI4Bharat's IndicConformer 600M won. Sarvam is out:
no key. All of it stays on this Mac.

- `MeetingRouting` (in `MeetingLanguage.swift`) cuts each side into 4 to 8 s stretches at the
  quietest 100 ms, raises the level (that meeting sat at -44 dB) and asks `LanguageCheck` per
  stretch. A meeting is Tamil when at least 10% of stretches are Tamil at 0.9+ (that meeting
  24%, an Indian-accented English one 0%). Cutting at pauses alone failed on non-stop talk.
- In a Tamil meeting a stretch stays Parakeet's when Parakeet's mean token confidence is 0.85+,
  the check gives Tamil under 0.5, and Parakeet heard at least 0.7x IndicConformer's words:
  a whole English sentence. Every other stretch is `TamilSpeech`'s. English words inside a
  Tamil sentence come out in Tamil letters; that is the model, accepted.
- `LanguageCheck` is SpeechBrain VoxLingua107 ECAPA (Apache 2.0), converted to CoreML and
  shipped as `Resources/LanguageCheck/LanguageID.mlpackage` (41 MB float16; int8 changed 2 of 133
  calls). CPU only: its pooling shape follows the input length, which the GPU path refuses.
  It never hears Indian English as English, hence Parakeet's confidence for that side.
- `TamilSpeech` is the CoreML copy `phequals/indic-conformer-600m-multilingual-coreml-rnnt`,
  revision pinned, 0.6 GB, downloaded to `Application Support/SigmaFlow/Models/IndicConformer/`
  the first time a meeting is heard as Tamil, never otherwise. Offline then, the meeting keeps
  Parakeet's transcript and Transcribe again retries. Three things that look like bugs:
  the prediction net takes the Tamil head's own token id (0 to 255), not the shared id, or it
  repeats every sound ten times; the INT8 model hears nothing in some windows depending only on
  the start offset, hence the nudge-then-split retry (empty stretches 13 to 4); and every
  prediction leaks an IOSurface into the autorelease pool unless each step has its own pool
  (the first 12-minute run crashed). The front end is NeMo's, matched to the TorchScript to 5e-6.
- Speed: 12 min in about 53 s in the debug build `make install` makes, 38 s in release.
  The hot loops are vDSP so a debug build is not 3x slower; keep them that way.
- The .md has `Language: English` or `Language: Tamil and English`, shown beside Speakers.
  Transcribe again (a ghost menu on the transcript bar) redoes a meeting the other way and
  replaces the .md, hand edits included, with no Undo (Gokul, 4B).

**Calls** (13 Oct 2026, [docs/mockups/meeting-call-detect.html](docs/mockups/meeting-call-detect.html),
picks A A A B):

- `CallWatcher` polls Core Audio's process list every 2 s for a call app reading the mic
  (bundle-id prefixes for Zoom, Teams, FaceTime, Slack, Webex, Discord; never WhatsApp or
  Telegram, whose voice notes would ask; never SigmaFlow itself). **Any browser** counts:
  a process is known by the outermost `.app` it sits in, and that app is a browser when it
  is on the list of about 25 or Launch Services says it opens https links. Safari's mic
  is held by `com.apple.WebKit.GPU`, which sits in no app; it is named after the browser
  in front. Until 19 Oct 2026 browsers matched by the helper's own label, case-sensitively,
  and Dia (`company.thebrowser.browser.helper`, lowercase b) never asked once. A call ends
  when its app has let go of the mic for 5 s. `CallPrompter` shows `CallPromptPanel` above
  the Dock: SigmaFlow's icon, "Record this meeting?", With video / Audio only (no Not now
  since 5 Nov 2026; a close icon under the pointer since 8 Dec; it goes unanswered after
  20 s, see Video below). It stops a
  recording it started when that call ends; a recording started by hand never auto-stops.
  `Settings.askToRecordCalls`, on by default, on the Dictation tab.
- **A call recording says where the call was** (4 Nov 2026, Gokul: a Cliq call and a
  meeting looked the same). The .md's `From:` line is the call app, or for a browser call
  the site (`CallSite`: "Zoho Cliq", "Google Meet"), and it is set for a recording started
  by hand during a call too; a meeting with no call has none. The list shows it as a pill
  (`CallPill`, MeetingsPage.swift, 3 Dec 2026; Paper Explorations "Meetings list: where the
  call app goes", Mobbin 7) in a lane of its own at the end of the title's room, before Open
  transcript: as wide as the widest app name in the library (`NameColumns.source`, capped
  at `DS.Material.callPillMaxWidth`), empty on rooms, gone while the name is typed. Until
  then it was a phone and the name right after the title, which started somewhere new on
  every row. Not near the button as plain text: that read as a second button. The pill
  does nothing when clicked.
  The site comes from asking the browser for its tabs' addresses at the start of the
  recording, through `osascript` as a child process (NSAppleScript off the main thread never
  got its reply; `NSAppleEventsUsageDescription`; one macOS question per browser),
  matched against a short list: a meeting room (a Meet code, Zoom's web client) anywhere
  wins, then a call app in a window's front tab, then the only call app open. Refused, or a
  browser with no Apple Events (Firefox), it stays the browser's name. Accessibility titles
  were tried first: Dia cuts them short behind its profile name, and Chromium shows no
  addresses without its whole accessibility tree switched on. Addresses are never kept.
- **Every** meeting recording also runs `SystemAudioTap`: a Core Audio process tap on
  everything the Mac plays except SigmaFlow, so the other side is heard even through
  AirPods. Needs `NSAudioCaptureUsageDescription`; refused, it records silence and the
  meeting is the mic alone. At Stop a call side that heard anything is merged with the mic
  into one stereo file (`MeetingAudio`): **mic left, call right, never mixed**. Play folds
  the two into one channel on the way out (`MeetingPlayer`, AVAudioEngine through a mono
  mixer; 4 Nov 2026, Gokul heard himself in one ear and the call in the other); the file
  stays split, so other apps still play it that way.
- **Call tones are silenced before anything listens** (`MeetingTones`, 4 Nov 2026): a Cliq
  call's ringing and three hang-up beeps came out as "ஹம் ஹம் ஹம்" and "உம் உம் உம்" rows.
  Five windows in a row whose six strongest bins hold 97%+ of the sound, at 300 Hz or above,
  widened while 90%+ at the same pitch, become zeros in a temporary copy that Parakeet,
  IndicConformer and the diarizer hear; the meeting's file keeps them. On 4.4 hours of
  calls it found only tones; mains hum (148 Hz) is why the floor exists. A warbling
  ringtone heard through someone's mic is only partly caught. Any change to the audio moves
  `MeetingSamples`' gain a hair, and a Tamil transcript then differs in small words all the
  way through (the model is deterministic, just that sensitive); that is not a regression.
- A two-sided file is transcribed per side, and **both** sides are diarized: everyone is
  Speaker 1, 2, 3, numbered across both sides by first word. The mic side is not labelled
  with the user's name: any sound the Mac plays makes a room meeting two-sided, and on
  14 Oct 2026 that put five people in a room under "GRJ" (Gokul asked for numbers instead).
  Echo through laptop speakers is removed word by word (a mic word the call side also has
  within 1 s goes). Rows break at 1.5 s pauses.
- UI copy here is titles and buttons only. No how-it-works, privacy or consent lines
  (Gokul, 13 Oct 2026, emphatically).

**Video** (5 Nov 2026, [docs/mockups/meeting-video.html](docs/mockups/meeting-video.html), picks
03 33 12 15 20 22 27 30 31; Figma 3.25 to 3.28, O4.5 to O4.7). A meeting can be filmed as well as
heard.

- **Asked on the call card, and nowhere else.** Its two buttons are the answer, With video and
  Audio only (called Sound only until 30 Nov 2026); there is no Not now. Unanswered, the card
  waits `DS.Motion.callAnswerWindow` (20 s), held while the pointer is on the card
  (`HoverHostingView`, shared with the correction notice), and goes; nothing is recorded. The
  answer is `Settings.recordVideo`, and ⌃⌥M and Record meeting, which have no card, follow it.
  Audio only until the card is first answered.
  **The fade is the only sign of time** (8 Dec 2026, Gokul; the 2 px line along the foot is
  gone): the card fades evenly from full strength to nothing over its last
  `DS.Motion.callHurryWindow` (3 s). **A click anywhere else starts that fade at once** (7 Dec
  2026, Paper Explorations, "Call card: ten ways it goes away", 2; Gokul: the card sat over the
  call for 20 s whatever he did). The pointer back on it brings it to full strength and holds
  it; leaving fades it again over what is left. Other apps' clicks come from a global `NSEvent`
  monitor (no Accessibility needed for mouse events), SigmaFlow's own windows from a local one.
  **A quiet close chip shows only while the pointer is on the card** (8 Dec 2026, Gokul,
  reversing his own "never a third button to close it" of 5 Nov; Paper Explorations, "Call
  card: a quieter close icon", 1C, picked from six places and three weights): 22 px, the
  card's own glass, a grey cross, centred on the card's top right corner, half outside it.
  Closing records nothing. The card's glass is its whole window, so the chip is a child window
  (`CallCloseChip`) pinned to that corner; crossing between the two windows is an exit and an
  entry, so "pointer on the card" is read from the pointer's place once both have reported
  (`pointerMoved`), and a hidden chip ignores the mouse. Gokul's ask with it: the close must
  not look like the answer, so the two answers (`CallAnswerButton`) are 36 tall, share the row
  to the card's right edge and are a shade brighter (`selectedFill`, `borderStrong`). Every
  clickable part shows a hand through `PointerArea` and `BackgroundCursor` (NotesPanel.swift),
  since SigmaFlow is behind the call and SwiftUI's hover never fires there. Still no Esc.
- `MeetingVideo` (ScreenCaptureKit) films the call's largest window when `CallWatcher` knows
  the call, followed even when covered, else the screen under the pointer with SigmaFlow's
  windows left out; the window closing mid-call carries on with that screen. The screen's own
  size, up to 30 fps, HEVC at up to 20 Mbit/s, to a staged `<id>.video.mov` in 10 s fragments, so a
  crash leaves a film `recoverUnfiled` still makes into a video. The writer's session starts at
  the host time the sound started, so the gap before the first frame is an empty edit and the
  two stay level. No Screen Recording: the system is asked and that meeting is sound only.
- **Stills** (31): once a second a 64×40 luma copy (vImage, straight from the frame) is
  compared with the second before and the last still; settled (under 3% of cells changed) and
  new (6%+ since the last still, 5 s apart at least) is kept as a 1920 px JPEG in
  `<id>.screens`, filed into `Screens/` like live notes' screenshots, so each is a row and
  search reads it (30), labelled On screen in a filmed meeting's moments. The thresholds are a
  first guess; tune them on a real call.
- At Stop the meeting is filed with its sound and transcribed at once; `MeetingMovie` then
  makes `<name>.mp4` (15) from the film, copied as it is, and the sound folded to one channel
  (`MeetingAudio.fold`), and `attachVideo` moves it in under the name the meeting has by then.
  The .m4a stays the record the transcript is made from. Rename moves the .mp4 too.
- The transcript (22) puts `MeetingVideoColumn` left of the lines and its bar says Video in
  place of Time and Transcription. Play, a line and the picture all play the .mp4 through
  `MeetingPlayer.video` (AVPlayer): one clock for picture, sound and the filled line.
- Measured 5 Nov 2026 with `SigmaFlow --video-check SECONDS FOLDER` (start it with `open -n -a`,
  so the app's own Screen Recording grant applies; its report is FOLDER/report.txt): the whole
  3024×1964 screen, SigmaFlow 3.3% of one core, the encoder about 1%, 0.9 GB an hour for a
  mostly still screen. 13 (a live picture on the recording row) is still Gokul's call.
- **Highest quality** (3 Dec 2026, Gokul: films looked low quality, "highest quality possible").
  The size was already the screen's own; 4.5 Mbit/s starved anything that moved (a shared screen
  scrolling, faces), so the ceiling is 20 Mbit/s, at most 9 GB an hour, a still screen still
  about 0.9. A call window takes the scale of the screen it is on: the filter's `pointPixelScale`
  said 1 on the MacBook's Retina screen and a call came out 1512 by 948. The browser's tab film
  matches (see Browser extension). 4:2:0 colour stays: 4:4:4 needs an encoder profile not every
  Mac has.
- `--snapshot-root DIR` draws `--snapshot-dir` pages over a made-up SigmaFlow folder.

Old recordings from before 13 Oct 2026 are still under `Application Support/SigmaFlow/Meetings/<id>/`
with `meeting-types.json` and `voices.json` beside them. Nothing reads them; moving any of them
into the SigmaFlow folder is Gokul's call, recording by recording.

### Live notes and Conversations

**Conversations** (16 Oct 2026, [docs/mockups/notes-home.html](docs/mockups/notes-home.html),
picks 1B 2C, photos C+D, logo 05 A) is live notes' home: its own sidebar page under Meetings
(Carbon `notebook`), its own folder `~/SigmaFlow/Conversations/<yyyy>/<MM Month>/<name>/`, laid
out exactly like Meetings. `MeetingLibrary.conversations` follows `MeetingLibrary.shared` for
the SigmaFlow folder; both reload when the app comes to the front. The page is `MeetingsPage(kind:
.conversations)`: Take notes and ⌃⌥N in place of Record meeting, no recording drops, and each row
shows `PhotoStacks` before Open transcript: three stacks, up to nine photos picked at random
(a seeded shuffle, renewed each time the page appears, still while you look), dealt one to each
stack in turn, +N for the rest; the photo under the pointer rises and comes to the front. The
list reads 96 px copies (`ThumbCache.small`), never the full photos. The transcript view takes
the library it belongs to and names its back button after the page. A notes recording left by a
quit is filed as a conversation (its `.photos`/`.screens` staging folders give it away).
Conversations recorded before this page sit in Meetings; each moves only with Gokul's yes.
The sidebar's wordmark has the app icon beside it, as a rounded tile with a thin edge.

### Live notes

16 Oct 2026, [docs/mockups/live-notes.html](docs/mockups/live-notes.html) (picks across five
rounds; the final ones are in the mockup's header). ⌃⌥N opens a card in the top right corner
that writes down a conversation **in the room** as it happens; Stop files it as a meeting.
Built in steps, each installed for Gokul to try: (1) the card, live English, Stop to a meeting;
(2) Tamil a line at a time; (3) a camera photo every 30 s; (4) screenshots, Right ⌘ + S;
(5) dictation alongside with dictated words left out. All five exist (16 Oct 2026).

- **Microphone only, never the call tap.** Calls are Meetings' job (Gokul: "strictly for
  in-person conversations"). Notes and a meeting recording refuse to run at the same time.
- `NotesSession` records with `MeetingRecorder` into the staging folder (so a crash leaves a
  file `recoverUnfiled` turns into a meeting) and hands every 16 kHz buffer, through one
  `AsyncStream` drained by one task, to `NotesTranscriber`. Stop files the audio exactly as a
  meeting's Stop does and transcribes it again whole; the live lines are a draft and are not
  saved.
- `NotesTranscriber` owns its **own** `StreamingUnifiedAsrManager`, loaded at ⌃⌥N and released
  at Stop. Dictation's shared one (`UnifiedModels`) holds one conversation's state and can't
  serve both. Measured: 515 s of speech decoded in 33 s, 155 MB peak with both loaded.
- **Lines follow the voice, not the words.** Silero VAD (FluidAudio, threshold 0.5, 1 s of
  silence ends a line; Gokul asked for 1 s, a meeting's rows use 1.5) opens and closes lines,
  and each English token goes into the line it was spoken in. Tested on the 13 Oct Tamil
  meeting: Parakeet Unified writes nothing at all for long Tamil stretches, so lines made
  from its words left whole minutes out. A word piece without a leading space follows the
  previous piece's line ("cust" + "omer"). A long line ends at a sentence end after 12 s,
  and anywhere after 20 s. The VAD model downloads (a few MB) the first time notes open.
- **Tamil, a line at a time** (step 2). Once a line has ended and 2 s have passed (the
  streaming model hears about a second behind), its audio, raised to -20 dB as
  `MeetingSamples` does, goes to `LanguageCheck`. Surely Tamil (0.9+), or maybe (0.5+) with
  Parakeet unsure (<0.85): IndicConformer hears the line and replaces it. From the second
  surely-Tamil line on, the conversation is Tamil and every line follows `MeetingRouting`'s
  rule (English only for a confident, whole English sentence), and lines already left as
  English are heard again while their audio is kept. While a line is spoken, the check runs
  every 2.5 s; once surely Tamil, its English guess gives way to grey blocks, one per second
  of speech, until the Tamil lands (2.5 s alone is too little: 0.00 at 2.5 s for a line that
  was 0.93 whole). Three dots read as stopped; the blocks, with no word saying Tamil, were
  Gokul's pick ([docs/mockups/live-notes-tamil-wait.html](docs/mockups/live-notes-tamil-wait.html), round 1 C). Since 30 Nov 2026 (Gokul: blocks alone looked
  stopped) the blocks sit under a turning orb and TRANSCRIBING TAMIL: Jakub Antalik's Searching
  thinking orb at 20 pt, MIT, copied in from libraries.dev as `Sources/ThinkingOrbsKit` (its
  README says which commit and why it is not a SwiftPM dependency; never edit it in place).
  On that meeting: 55 of 68 lines
  Tamil, the first line matching the saved transcript; English recordings: 0 lines Tamil.
  740 s decoded in 48 s, 274 MB peak. Audio is kept only back to the oldest undecided line.
  **A held line that turns to English is split** (30 Nov 2026, `checkSwitch`): with no pause
  between, one line was Tamil then English, said TRANSCRIBING TAMIL through 17 s of English
  and came out English with the Tamil lost. Every 2.5 s a held line's newest caught-up 4 s is
  read by Parakeet's confidence (6+ pieces at 0.85+), the language check only vetoing at 0.9+
  (it never hears Indian English as English); then the line ends there and the English goes
  on as a new line. On that recording the Tamil half landed 7.7 s after being held; 8 min of
  the 13 Nov Tamil meeting split once, where the speaker really turned to English.
  A landed Tamil line drips in a word at a time like English (`DS.Motion.wordPace`).
  `SigmaFlow --notes-check AUDIO` plays a 16 kHz mono recording into the live transcriber at
  real speed and prints each line's language changes; run it from a copy of the staged
  bundle (LanguageCheck ships inside it, and any `make install` pkills it).
- `NotesPanel` never becomes key, like the HUD: the app in front keeps the keyboard. Fixed
  width, the height is the user's (the bar at the bottom), the status row drags it; it reopens
  where it was left for the rest of that run. Pause stops writing and feeding, so the file and
  the line times share one clock with no gap.
- The line being spoken uses the dictation overlay's `WordFlowText` (one word every 130 ms,
  blurring in); older lines pass `returning`, so a line scrolled back into view doesn't replay
  its entrance. The HUD never passes it.
- **The cursor needs a private switch.** macOS ignores `NSCursor.set()` from an app that isn't
  in front, which SigmaFlow never is while the card floats over someone's work (tested 16 Oct:
  nothing changed). `NotesPanel` turns on SkyLight's `SetsCursorInBackground` for our own
  connection, and `CursorArea` tracking views set the open hand (move) and up-down arrows
  (height). Without the switch everything works; the cursor just doesn't change.

- **Camera photos** (step 3): `NotesCamera` runs the camera the whole time it is on (the
  green light is honest) and takes a photo at 2 s, then every 30 s of recording; each is
  shrunk to 960 px JPEG (about 100 KB) into `Recording/<id>.photos/00-30.jpg`. The camera
  button starts on at every ⌃⌥N and is faint while off. At Stop, `MeetingLibrary.movePhotos`
  renames them `[ 16 Oct ] Fri 10.32 am - 00-30.jpg` into `<meeting>/Photos/`; renaming the
  meeting changes none of them. A photo belongs to the row being spoken when it was taken
  (the last row starting at or before it; the first row takes earlier ones), the same rule
  on the card and in `placingPhotos`, which reads the Photos folder every time a transcript
  is written, so Transcribe again keeps them. The .md carries them in the time cell,
  `| [00:30] ![](<Photos/… - 00-30.jpg>) | **Speaker 1:** … |`, so any Markdown app shows
  them; the row parser and speaker rename were changed to read past it.
- `PhotoThumb` / `PhotoPeek` (UI/PhotoPeek.swift): hover a photo and a 256×160 view opens
  in its own small window, left of the notes card or right of a transcript row, so nothing
  clips it. Hover tracking uses `PointerArea` (`.activeAlways`), because SwiftUI's hover
  doesn't fire while SigmaFlow isn't the app in front. Snapshot runs leave the tracker out.
  Hardened runtime: the camera needs `com.apple.security.device.camera` and
  `NSCameraUsageDescription`.
- **Screenshots** (step 4): `NotesScreen` (ScreenCaptureKit) captures the screen the pointer
  is on with SigmaFlow's own windows excluded, so the card never covers what was shown. JPEG,
  1920 px at most (a Retina PNG every 15 s would pass a gigabyte an hour). The laptop button
  turns one every 15 s on (off at every start); a timed one identical to the last (32×20 grey
  print, mean difference under 2) is not kept. **Right ⌘ + S** takes one whenever, only while
  notes are open (`HotkeyMonitor.onScreenshotKey`, device bit, so Left ⌘ + S stays Save).
  Right ⌘ is also the push-to-talk key: its press has already begun a dictation, so
  `DictationController.screenshotKeyPressed` cancels it, ignores the coming release, and
  clears the double-tap window (two quick screenshots must not latch hands-free). The HUD can
  flash for a moment; Gokul accepted that and may ask for another key later. Screenshots are
  rows of their own (`MeetingLine.screens`, empty text, no speaker), `| [00:45] | ![](<Screens/…>) |`
  in the .md, put back by `placingScreens` after `placingPhotos` every time a transcript is
  written; photos never attach to a screenshot row. Screen Recording is asked for at the
  first press of the button or the key.
- **Dictating while notes run** (step 5, 7B): both work at once, each with its own mic
  engine and its own Parakeet Unified copy; the HUD shows above the Dock as always. While
  dictation's mic is open (`DictationController.state` is `.starting` or `.listening`, a
  `didSet` tells `NotesSession.dictationChanged`), `MeetingRecorder.isMuted` writes zeros in
  place of sound: the line never appears live, the saved meeting (transcribed from the file)
  has no words there, and the file holds nothing of what was dictated. The clock runs on, so
  photo and screenshot times stay right. Anyone else talking meanwhile is left out too
  (accepted). The card's meter falls flat while muted.
- The card's row holds four buttons beside REC, timer and meter in 400 pt, so its buttons
  are `AppButton(compact: true)` (26 pt) and the meter has 6 dots.

### Insights

A second tab on Transcriptions (History | Insights, 18 Oct 2026,
[docs/mockups/insights.html](docs/mockups/insights.html), picks 2A 3A 5A 7A 8B, 9A 10B 11B 12B).
`Support/UsageInsights.swift` works the numbers out from `runs.jsonl` every time the tab draws,
nothing stored; `UI/InsightsView.swift` draws three cards (rethought 21 Oct 2026,
[docs/mockups/insights-revamp.html](docs/mockups/insights-revamp.html), A written as A1 Plain):
Today, a year of GitHub-green squares headed by the time saved a day, and a
bookcase of 31 famous books (`FamousBook.all`, covers in `Resources/BookCovers/`, from Open
Library, which belong to their publishers). Time saved is words at 40 a minute less talking and
waiting. Dictations only, never meetings.

- **Fun facts, never goals** (Gokul, angrily, 18 Oct 2026): no streak, no "next book", no
  progress colour, no Matched label, nothing that drops after a missed day. The covers are all
  black and white; books shorter than the user's words are bright, longer ones dark.
- **A shelf must never be wider than the width it was measured from.** The window's
  `.contentMinSize` grows the window to fit rigid content, so a gap computed from the width that
  overshoots by a point widens the window, which widens the gap: an endless layout loop that
  freezes the app on launch. Widths are read off an empty strip, gaps round down.
- **Today leads** (21 Oct 2026, Gokul: people hold today and this week, not 3,574): "SigmaFlow
  wrote 97% of your words today", then the day as a sum, written with SigmaFlow + typed by you
  = your words today (the 19 Nov 2026 copy audit took the sum out; Gokul wanted it back on
  20 Nov, 1.3.2), then "Typing all N yourself would have
  taken about M minutes" at 40 a minute. Never "you said": the words are SigmaFlow's. The all-time words and
  dictations live in the bookcase's sentence; the squares' heading is the time saved a day
  ("You've been saving about 35 minutes a day with SigmaFlow"), with one sentence under it
  saying where it comes from ("On a typical day, SigmaFlow writes about 2,400 words for you, so
  you don't have to type them", `UsageInsights.averageDay`, the count rounded). Never a sum for
  the reader to check: on 19 Nov 2026 Gokul turned down "Typing the 2,419 words... takes about
  60 minutes. Saying them takes about 25. The other 35 are yours." as math homework, a number
  out of nowhere, and a tagline. The four tiles, words a minute and the next-100,000 line are gone.
- **Typed words**: `Support/TypedWords.swift` counts typing from `HotkeyMonitor`'s tap
  (`onTyping`), which already sees every key in every app: a word is letters then a space,
  Return, Tab, an arrow or a ⌘/⌃ shortcut, as a dictation's words are counted by spaces; Delete
  back into a word just ended uncounts it. Only the number is kept, one a day, in
  `typed-words.json`, never the keys. Password fields never reach the tap (Secure Input).
  SigmaFlow's own keys (the paste, Power mode's Return, a style's ⌘C) carry
  `TypedWords.ownEventMark` in `eventSourceUserData` so they never count; a new synthesized key
  must carry it too. Always on, no switch. Counting began 21 Oct 2026.

### Search

Meetings and Conversations search by meaning, and a conversation's photos and screenshots by
what is in them (19 Oct 2026, [docs/mockups/picture-search.html](docs/mockups/picture-search.html),
picks 01 B 02 A 03 B 04 A 05 B; the 18 and 19 Oct tests are in memory, not the repo). Gokul's
test case: ten conversations, two with a red t-shirt, "red t-shirt" must find both.

- **Three readings of every picture**, by `Search/PictureReader.swift`, quietly after each
  transcript is written and for older recordings after launch: the words on it (Apple
  Vision, `PictureText`; exact for codes like INV-20431, blind to Tamil), what is in it
  (`PictureDescriber`, Gemma 4 E2B 4-bit in MLX, about 2 s a picture, 4 GB while loaded, let
  go after), and how it looks (`SearchEncoder`, EmbeddingGemma 2, text and pictures in one
  768-number space). Descriptions alone missed one of the two red t-shirts; the look found
  both. Every spoken line gets a vector too. Nothing shows while it works (04 A); it waits
  while a recording, notes, a transcription or dictation runs.
- **The index is a cache**: `Application Support/SigmaFlow/Search/<Meetings|Conversations>/<date
  name>.json` (`SearchIndex`), line vectors keyed by the words, pictures by path and file
  size. Deleting it costs a re-read. **The descriptions are also the .md's image text**,
  `![a whiteboard with …](<Photos/…>)` (`MeetingMarkdown.image`/`images`/`describing`): written
  only where a picture has none, so a hand edit wins and is what search uses. The MCP
  helper parses and searches them too; keep both parsers in step.
- **Scoring** (`SearchIndex`): exact words always count; by meaning, a moment counts at
  0.70 and up and within 0.08 of the search's best; a picture's look is lifted 0.06 before
  comparing (it runs lower than words). Tuned with `--search-check`; retune there, not by eye.
- **The list** stays a list of recordings; up to three moments under each, best first then
  in time order, then "N more" in place. A picture opens large (`PictureViewer`), Go to this
  moment opens the transcript there with the row filled; a line opens it directly. The
  exact words answer at once, meaning after `DS.Motion.searchPause`.
- **Models**, downloaded on first need into `Application Support/SigmaFlow/Models/`, pinned:
  EmbeddingGemma 2 (FluidInference's Core ML copy, 0.9 GB, text and vision only; the first
  load compiles for the Neural Engine, about 90 s once), Gemma 4 E2B (3.3 GB, only once a
  recording has pictures), and MLX's GPU kernels (64 MB). **SwiftPM on the command line
  cannot compile Metal**, so `mlx.metallib` comes from the PyPI wheel `mlx-metal` of the
  exact MLX version mlx-swift is built on (mlx-swift 0.32.3 = MLX 0.32.2), and
  `mlx_metal_set_metallib_path` points MLX at it before any operation. Bumping mlx-swift
  means bumping that wheel's URL and checksum with it. The Makefile builds C and C++ with
  -O2 even in debug: MLX at -O0 is several times slower.
- `EmbeddingGemma2Tokenizer.swift` and the text half of `EmbeddingGemma2.swift` are adapted
  from FluidInference/FluidUse (Apache 2.0); the picture half follows the model card and
  matches sentence-transformers to cosine 0.997.
- `SigmaFlow --search-check FOLDER QUERIES.txt [--raw]` reads every recording under FOLDER as
  the app does, writes descriptions into those .md files, and prints each query's moments with
  scores. Its index is `Application Support/SigmaFlow/SearchCheck`; point it at a copy.

### First open

19 Oct 2026, [docs/mockups/onboarding.html](docs/mockups/onboarding.html) round 6, picks 1A 2B
3A 8E. A fresh install opens on a setup window of its own (`UI/OnboardingView.swift`, logic in
`Support/FirstOpen.swift`), a SwiftUI `Window` scene with id `welcome`; the main window's
launch is suppressed until `Settings.firstOpenDone`. Steps: Welcome, Two quick permissions,
Hold Right ⌘ and talk, Tap Right ⌘ twice (hands free), the folder, Meetings, two ways (28 Oct
2026: record one, or drop a file on the right tile to file it as a meeting), then Open SigmaFlow
lands on Transcriptions, or on Meetings when a recording was dropped. Onboarding is the one place a step carries a line or two under its title.

- **The talking steps are real dictations**, not previews: SigmaFlow is in front, so the
  overlay shows, nothing is typed, and each run is saved, which is why the app opens with
  them as its first transcriptions (8E). `DictationController.lastLanding` tells the window
  what landed and whether it was hands free.
- **Parakeet Unified EN downloads from launch, never named** (Gokul, 18 Oct 2026), and becomes
  the model unless another was picked meanwhile. Until it lands, `waitsForModel` holds the key
  back and the field shows a nameless line (2B); a failed download offers Try again and lets
  Continue through.
- A first open also makes Right ⌘ the key (the default otherwise is Right ⌥) and does not
  fire the system Accessibility prompt at launch; the permissions step asks instead and
  brings the window back to the front once the switch is on.
- An install that already has a remembered page counts as set up. App menu: Welcome to
  SigmaFlow opens the window again, changing nothing.
- Draw it: `--snapshot-dir DIR --pages welcome/welcome,welcome/talk` (steps: welcome,
  permissions, talk, handsFree, folder, meetings). Run it as a fresh install without touching settings:
  `-firstOpenDone NO -ApplePersistenceIgnoreState YES` on the staged binary (restored windows
  skip the launch rules).

### Autowrite

23 Oct 2026 as Write for me, renamed **Autowrite** on 26 Oct 2026
([docs/mockups/write-a-reply.html](docs/mockups/write-a-reply.html): round 1 picks 1A 2B 3B 4C 5B
reframed it; round 2 1A 2A 3B 4A; round 3 1-19 2-A 3-C 4 = 01+09+11). Hold the write key and
say what you want written ("reply to Priya, Thursday works but not before eleven"); SigmaFlow
reads the screen and types the writing where the cursor is. It never presses Return.
`Core/Autowrite.swift` holds the key, the screen, the prompt and the engines;
`DictationController` runs it as a dictation whose transcript is the ask (`isWriting`).
**In Figma** (19 Nov 2026): section 8 is the page as built (8.1 to 8.5 its states, 8.7 your own
model; 8.6 is the notes idea, drawn, not built) and O6 the overlay as built, spotlight included.

- **You can tell it from a dictation three ways** (round 3, 4-01, 4-09, 4-11): a pen in place of
  the dot and AUTOWRITE in place of REC; the screen it read, small, beside your words
  (`screenPicture`, from the same capture the engine gets, so it appears a beat after the key);
  and `UI/Spotlight.swift`, a click-through window per screen that dims everything but the front
  app's front window from the moment the key counts until the writing lands or is copied. The
  spotlight is SigmaFlow's own window, so the capture never has it in. It lights the window the
  words go into; the capture is still the whole screen under the pointer, which the picture shows.
- **The page** (27 Oct 2026, [docs/mockups/autowrite-page.html](docs/mockups/autowrite-page.html),
  round 1 1-03 2A 3A, round 2 B down the page, round 3 words): four numbered steps down the
  left, on the painting with no card (click where the text should go; hold the key and say it;
  let go; check it and send it yourself). **Steps never get a card; only what you can change
  does** (Gokul: one look for two things confuses). On the right, Key, AI model (the Styles
  page's engine, changed there) and Custom instructions. The copy is plain and complete on
  purpose (Gokul, angrily, at the clipped round 2 words); keep it that way.
- **Custom instructions** (`Settings.autowriteInstructions`, exported with the settings): one
  box, type or paste, how SigmaFlow should write for you, never about you and with no names in
  the placeholder. Kept only on **Save** (27 Oct 2026, Gokul: typing gave no sign it was kept;
  pick A over a Saved word or a toast): live once the box differs, then Saved with a tick for
  `statusHold`; leaving the page drops an unsaved edit, like a style. A click anywhere outside
  the box (Save too) takes the cursor out of it (`ClickOutsideEndsEditing`); AppKit won't. Autowrite only: styles
  and smart cleanup never read it (3A). A cloud model
  gets it whole in the system prompt; Apple's model gets the first 300 words
  (`WritePrompt.appleInstructionWords`) in the message beside the ask, where it follows them
  (in the system prompt it ignored them), and only then does a line under the box say so.
  Tested with `--write-check`: "Always write in French" held 3 of 3 on Apple; a different
  sign-off name fought the prompt's own first-name sign-off and held 1 of 2. **There is no
  built-in sign-off since 27 Oct 2026**: it signed with the Mac account's first name, GRJ on
  Gokul's Mac, and Apple's model put it under Cliq messages written like letters (5 of 20).
  Now 0 of 40; "Sign emails as Gokul." in the box signs 3 of 5 emails on Apple.
- **"Sure, here's the text for the box:"** Apple's model put that line in front of 20 of 50
  replies (27 Oct 2026). Every engine is wrapped in `WithoutPreamble`, which drops one short
  first line ending in a colon that both opens like one (Sure, Here is…) and names the writing
  (text, reply, the box…), and holds the overlay back while the first line could still be one:
  0 of 50 after, 83 of 83 cut across 250 saved replies, layout kept. Don't fix it in the
  prompt: rewording the last line wrote shorter replies and still did it (17 of 50), naming
  "Sure" and "Here is" made it 46 of 50, and a one-field (guided) reply dropped every line
  break and typed Priya's message back to her in 4 of 10. `@Generable` needs Xcode's macro
  plugin anyway; a `DynamicGenerationSchema` builds without it.

- **The screen and nothing else.** `ScreenReader` reads the screen the pointer is on with
  SigmaFlow's windows left out (`NotesScreen.image`), as Vision text, plus a JPEG for Anthropic
  only (OpenRouter's free router may pick a model that can't see). Captured when the key
  counts, while you talk. **No meetings, conversations or dictations** (Gokul, 21 Oct): a
  transcript can tag a line to the wrong speaker and a reply would repeat it as fact. User-written
  .md notes may come later (Figma 8.6, drawn, not built).
- **The engine is the Styles page's** (`Settings.styleEngine`), shown on the page and changed
  only there. Apple's model gets the screen's words cut to fit its window; it echoed the ask
  back until the instruction was fenced and named as one (`WritePrompt.user`).
- **The key counts after `DS.Motion.writeArm` (0.3 s) with no other key.** Right ⌥ and Right ⌘
  are half of everyday shortcuts (⌥1 to ⌥5 styles, accents, ⌘C); a key pressed while it is held
  calls `onWriteInterrupted`, which drops the run and lets the key through. The cost is the
  first 0.3 s of speech. No double tap, no hands free.
- **After release** the run stays `.finishing` (Esc abandons it, a second press is refused) and
  `writing` drives the overlay: what you asked, dim, over the writing as it streams; then the
  dictionary over the result, then `TextInjector.focus()`: a clear no (or SigmaFlow in front)
  copies it and shows it under COPIED for 5 s; anything else types it. Couldn't write shows the
  reason for 4 s. Its own 60 s watchdog; the dictation watchdog ends at the ask.
- **Not saved to Transcriptions**, not watched by the learner, never Power mode.
- `SigmaFlow --write-check "ASK" [--engine apple|claude|openRouter|local] [--sample chat]` writes against that sample
  (an email in Mail, or a letter-like Cliq message)
  and prints it as it streams. A cloud engine reads its key from the Keychain, which asks for
  permission from any copy but the one that saved it; check Claude in the app itself.

### Updates

12 Nov 2026, [docs/mockups/app-updates.html](docs/mockups/app-updates.html), picks 10 + 02.
SigmaFlow updates itself from GitHub releases with Sparkle 2 (`Support/Updates.swift`). **It
asks nothing.** Once a day it reads `appcast.xml` from main (`SUFeedURL`), downloads a newer
DMG quietly, checks it against `SUPublicEDKey`, and Sparkle puts it in place when SigmaFlow
quits. Until then the sidebar's version line reads "1.1.0 is ready" with Restart (02), which
waits for a dictation, recording, notes or transcript to finish ("After this"). Waiting three
days, it restarts itself once the Mac has had no input for ten minutes and nothing runs.
Sparkle's own windows never show: `willInstallUpdateOnQuit` takes the install over, which also
stops its scheduler. There is no switch.

**Two places, and only two** (Gokul, 30 Nov 2026: "I do not want any other way somebody could
either search for an update or know that something has been updated"): the **Updates card**
at the foot of Settings, Your data (`UI/UpdatesCard.swift`; Paper Explorations, "Updates: five
directions", 2 Settings card), and the **silver badge** in the sidebar while a version waits.
The UPDATED notice above the Dock after an update (`UpdatedNotice`, 12 Nov) was removed that
day; don't bring back a notice, a menu item or a popover. The card shows this version, whether
it is the newest ("Up to date. Checked today at 9.02 am.", `Updates.lastChecked`, kept in
defaults), What's new (the GitHub release), and Check for updates, which runs Sparkle's quiet
`checkForUpdatesInBackground` (`Updates.checkNow`): a newer version downloads by itself and the
badge appears. Every state says what happened, why, and what to do next, with one button
(Gokul: "Couldn't check" alone is stupid): checking, downloading, ready (Relaunch to update to
1.3.4, Carbon `restart`), couldn't reach GitHub (Try again), the check didn't finish, and can't
update itself (Sparkle refused by macOS, Download from GitHub). **Downloading has no bar**:
Sparkle tells an app nothing about a silent download's progress, so the card says "Downloading
1.3.4 (42 MB)" from the feed's size; a bar would be made up. Look at any state without a
release: `SigmaFlow --show-update checking|checked|downloading:1.3.4|ready:1.3.4|available:1.3.4|offline|failed|blocked`
(with `--snapshot-dir` too); nothing is checked and Restart does nothing.

- **Sparkle's window can still show, and there is no skipping** (2 Dec 2026, Gokul: a version
  turned down by mistake had no way back). When an update can't go in quietly (the app's folder
  wants a password, a critical update), Sparkle shows its own Install / Skip This Version / Remind
  Me Later. A background check never finds a skipped version, so Check for updates said "Up to
  date" for good. Now `Updates` clears Sparkle's `SUSkipped*` keys at launch and before every
  check, and a version found but not put in place (closed, skipped or put off) is
  `Status.available`: the card says it is available with **Update to 1.3.6**, the sidebar shows
  the Relaunch card as **Update SigmaFlow** with the badge, and both call `installAvailable`, the
  user-initiated `checkForUpdates()`, the one time Sparkle's window is let show.
- **Releasing** is `make release` after raising `CFBundleShortVersionString` and
  `CFBundleVersion` (Sparkle compares the build number) and writing `docs/releases/<version>.md`,
  committed and pushed. It builds from a clean worktree of the pushed commit in
  `~/Library/Caches/SigmaFlowBuild/release-src`, so uncommitted work here never ships; signs the
  DMG; creates the GitHub release with `SigmaFlow.dmg`; and only then commits `appcast.xml`
  (`Tools/appcast.py`), so the feed never names a missing file.
- **The signing key** is ed25519, account `sigmaflow` under `https://sparkle-project.org` in
  Gokul's login keychain (made 12 Nov 2026; the two other Sparkle keys there belong to other
  apps). Lose it and no installed copy can be updated again, only replaced by hand. Back it up
  with `generate_keys --account sigmaflow -x FILE` (the tools are in
  `~/Library/Caches/SigmaFlowBuild/sparkle-2.10.1/bin`, fetched by `make sparkle-tools`).
- **Every release must be signed with "SigmaFlow Dev"** (or, later, the same Developer ID).
  TCC holds Accessibility against that certificate's fingerprint; tested 12 Nov 2026 with a
  fake 1.1.1 through a local feed: downloaded, verified, installed on quit, hotkeys listening
  after relaunch, no quarantine.
- **Three things that look like bugs.** Sparkle is weak-linked (`-weak_framework`) and checked
  with `NSClassFromString`, so a framework macOS refuses costs updates, not the app: the first
  install died at launch because the hardened runtime wants a library to share the app's Team
  ID and a self-signed certificate has none. The fix is
  `com.apple.security.cs.disable-library-validation` in the entitlements (Gokul's call, 12 Nov
  2026); drop it once there is a Developer ID. The framework's XPC services are deleted from
  the bundle (they are for sandboxed apps). And Sparkle logs a 404 for the feed in any build
  whose `appcast.xml` is not on main yet; it is silent.
- Copies from before 1.1.0 have no updater; their owners download 1.1.0 by hand once.
- **The Relaunch card** (30 Nov 2026, Gokul's own sketch, after "1.3.4 is ready" read as vague
  and ten variations A to J on the Explorations page; drawn there as K): while a version waits,
  the sidebar's foot is one card, all of it a button (`UI/RelaunchCard.swift`): SigmaFlow's icon,
  "Relaunch to update" with Carbon `restart` beside it (not an arrow: it relaunches, it goes
  nowhere), the waiting version in the silver badge under the words, all top-aligned. Pressed while
  something runs it reads "Relaunching soon" and relaunches once nothing does. The word is
  Relaunch everywhere now, the Settings card too.
- **The silver badge** (30 Nov 2026, Gokul: libraries.dev's Metal, silver): the waiting version
  sits in `SilverBadge` (UI/SilverBadge.swift) inside the Relaunch card. It is
  libraries.dev's MetalFxKit `MetalBadge` ported by hand (MIT, Jakub Antalik, repo commit
  4eb9191), its shader `mfxLiquidMetal` copied unchanged into `Shaders/LiquidMetal.metal` (itself
  Paper Shaders' `liquidMetal`, Apache 2.0), silver preset on the dark theme, no reflections, tilt
  or pointer bend. The package is not a dependency: SwiftPM would pull its other kits and their
  shaders too. It redraws at 30 a second (`DS.Motion.badgeFrame`), holds still while SigmaFlow is
  not in front and under Reduce Motion. Look at it with `--show-update ready:1.3.4`. Drawn in
  Paper Explorations, page "Updates: five directions", as a still stand-in.
- **In Figma** (12 Nov 2026, frozen): the component set Version line (State=Version, Ready,
  Restart waiting) at the foot of every Sidebar variant, and Overlays section O7 Updates (O7.1
  ready, O7.2 after this, O7.3 the UPDATED notice, removed 30 Nov 2026).

### Browser extension

12 Nov 2026, [docs/mockups/browser-extension.html](docs/mockups/browser-extension.html), picks
01 02 04 07 09. Browsers don't let Accessibility read their text boxes, so in Gmail, Cliq on
the web or a help desk the learner never fired and Autowrite only had a screenshot. A Chromium
extension (`BrowserExtension/`, Manifest V3) does both from inside the page, and nothing else:
the box SigmaFlow just typed into, and the page's words while the Autowrite key is held.

```
extension (background.js, content.js)  <- native messaging ->  sigmaflow-browser  <- unix socket ->  Support/BrowserBridge.swift
```

- **The helper** (`Sources/SigmaFlowBrowserHost`, bundled as `Contents/MacOS/sigmaflow-browser`,
  signed before the app like the MCP helper) is a relay: Chrome's framing (4-byte length, JSON)
  both ways, plus its own `browser` frame (who started it) and `status` frames (SigmaFlow there
  or not). It never exits while the port is open, waiting for the app: the open port keeps the
  extension's worker alive. It names the browser by its parent's `Contents/MacOS` path, not by
  `.app`: Chrome runs from a code-sign clone called `Google Chrome.app.bundle` in a temp folder.
- **The app** listens on `Application Support/SigmaFlow/browser.sock` (0600) and writes the
  helper's manifest (`com.grj.sigmaflow.json`) into the NativeMessagingHosts folder of every
  installed Chromium browser (`KnownBrowser.all`: Dia, Chrome, Arc, Brave, Edge, Vivaldi,
  Chromium) at launch, except those removed in Settings (`Settings.browsersRemoved`). One
  connection per browser profile; a request goes to each in turn, first yes wins.
- **The extension ID is fixed** (`gcaepogaaolbllpamlfmbdnliikmmgfj`) by the `key` in its
  manifest. The private key is at `~/.config/sigmaflow/browser-extension-key.pem`, off the repo
  on purpose: upload it with the first Chrome Web Store submission so the store keeps that ID.
  Until it is on the store (`BrowserBridge.storeURL` nil), Add copies the extension to
  `Application Support/SigmaFlow/Browser Extension`, shows it in Finder and opens the browser's
  extensions page; it is dragged in with Developer mode on.
- **The store upload** is `make extension-zip` (the manifest without its `key`, which the store
  refuses), `FIRST=1` once for the first upload only (key.pem at the zip's root); every field
  the dashboard asks for is in [docs/chrome-web-store.md](docs/chrome-web-store.md), the policy
  in [PRIVACY.md](PRIVACY.md). Raise the manifest's `version` for each update. The zip is written
  to the build cache, never the repo.
- **PRIVACY.md must stay true** (13 Nov 2026, Gokul handed it to Claude): it is the store's
  privacy link and a public promise. Any change to what the app or the extension reads, keeps
  or sends anywhere (a new cloud engine, crash reports, the Zoho Meeting import, longer watch
  times, new extension permissions) updates it in the same commit, before it ships.
- **Every site from the start (04)**: `<all_urls>`, one install warning. Content scripts are
  never told to do anything by the page; the background calls `globalThis.sigmaflow` through
  `chrome.scripting` only when the app asks. Password inputs never count. A site switched off in
  the toolbar card (07, `chrome.storage.local` `off`) answers nothing.
- **Learning (point 1)**: `CorrectionLearner.watch` takes a `WatchedField`: `AccessibilityField`
  as before, or `BrowserField` when the front app is a connected browser. The page remembers
  the focused box under a token (a WeakRef), so later reads follow that box as an AX element
  would. No new screen: the correction card is the same as in Mail.
- **Autowrite (point 2)**: `ScreenContext.page` stands in for the screen's words in the
  prompt (cloud up to `cloudPageLimit`, start and end kept, `headAndTail`). The overlay keeps
  the screenshot and frames it with four white scan corners (`ScreenScan`) when the page was
  read too ([docs/mockups/autowrite-what-it-read.html](docs/mockups/autowrite-what-it-read.html),
  09 without its WHOLE PAGE line, 13 Nov 2026). Gokul turned down a card with the site, title
  and word count in place of the screenshot (the screenshot always stays), and then a stack of
  sheets behind it (07, 12 Nov): blank or carrying the page's tiny words, they still read as
  plain white paper on screen.
- **Settings, Connections (01)**: "Your browser", a row per installed browser, Add / Connected
  and Remove. **The one-time card (02)**, `UI/BrowserAskPanel.swift`: the first dictation into a
  browser without the extension, learning on, once per browser ever (`Settings.browsersAsked`).
- `SigmaFlow --browser-check [SECONDS] --browser chrome [--draw FOLDER]` in place of the app
  (quit it first, they share the socket): waits for that browser's extension, prints the
  focused box twice and the page, draws the framed picture as FOLDER/scan.png, quits. Always
  name a throwaway browser with `--browser`: without it the check reads whatever page is open
  in Gokul's own browser (it did once, 12 Nov 2026, his inbox in Dia). Tested
  12 Nov 2026 against headless Chrome 147 with the extension loaded over the DevTools pipe
  (`Extensions.loadUnpacked`; branded Chrome ignores `--load-extension`).
- **Spelling fixed as you type** (16 Nov 2026, [docs/mockups/browser-autocorrect.html](docs/mockups/browser-autocorrect.html),
  picks 02 04 06 08; Figma O8.6, 9.18, 9.19, Browser toolbar card). The one thing the extension
  starts by itself: a word finished with a space or punctuation goes, with up to 120 characters
  before it, content.js to background to `spell.check` to `TypingFixes` (Support/TypingFixes.swift),
  which answers `spell.fix` with the Mac's own `NSSpellChecker.correction(forWordRange:)`, the call
  behind macOS's "Correct spelling automatically" (about 2 ms warm). The SigmaFlow dictionary sits on
  top: a word in it is right as typed, and a one-word rule is the fix only for a word the Mac also
  finds wrong. Never touched: all capitals, camelCase, digits, addresses and emails, non-Latin script,
  email and url inputs, code editors and code blocks, a plain input or text area with `spellcheck=false`
  or `autocorrect=off` (Google's search box), and Google Docs, Figma and the hosted code editors
  (`noFixHosts`). A rich editor is fixed even with `spellcheck=false`: Gmail switches the browser's
  checker off to draw its own lines, and skipping it (1.1.0) meant Gmail never got a fix. The word is
  read across the editor's own spans (`piecesBefore`), up to the start of its line. The fix goes in with `execCommand("insertText")`, so the page's editor hears
  it and ⌘Z undoes it, and is dropped if the text before the cursor changed meanwhile. A dotted line
  sits under it for 2 s (02). **Delete straight after** (keydown, window capture, before any editor)
  puts the word back with the space and sends `spell.kept`: remembered until quit, never written
  anywhere. It was a LEARNED term in the Dictionary (08) until 2 Dec 2026, when 67 typos ("tghe",
  "fo") had filled the Dictionary in two weeks (Gokul picked this over keeping only names); don't
  bring it back. `Settings.fixSpellingAsYouType`, on by default and
  exported, is one value shown on Settings, Connections (04) and in the toolbar card (06,
  `settings.set`); the app pushes `settings` at hello and on every change, and the extension sends
  nothing until it has heard them. Nothing typed is logged. `SigmaFlow --typing-check "TEXT" ...`
  prints the fix for each text's last word. Tested 16 Nov 2026 against headless Chrome 147 (text
  area, contenteditable, email input, `<pre>`, ⌘Z, the card's switch).
- **The extension reloads itself after an app update** (from 1.1.0): until it is on the store, a
  browser runs the copy `start()` refreshes in `Browser Extension/`, and never reloads it by itself,
  so an older extension saying hello is sent `reload` once per launch. 1.0.0 doesn't know it; that
  one copy is reloaded by hand on the browser's extensions page.
- **Recording and recordings in the browser** (extension 1.2.0, 30 Nov 2026; Jay's ask; Paper
  Explorations, page "Browser extension version 1", the only page for it: drafts are on its
  Archive page). The extension is a front end; every recording is still `MeetingSession` or
  `NotesSession`, filed and transcribed exactly as from the app. `Support/BrowserRecordings.swift`
  answers it and pushes `rec.state` and `rec.lines` (the last 200 lines) every 0.4 s when they
  change. Two pages: the **side panel** (`sidepanel.html`) and the **recordings tab**
  (`recordings.html`, `#meetings`, `#conversations`, `#dictations`, `#meetings/<folder path>?t=`:
  read only, exact-word search, a transcript that plays from any line).
  - **The toolbar icon opens the side panel; there is no popup** (extension 1.3.0, 3 Dec 2026,
    Gokul: "like how TwinMind is opening up"). `chrome.action.onClicked` opens it for the window
    (a second click closes it, through the panel's `panel:<windowId>` port), never Chrome's
    `openPanelOnActionClick`: that click is what lets tab capture film the tab, and a click
    inside a side panel alone doesn't count (Chrome gives side panels no activeTab). A call tab
    the icon wasn't clicked on is refused tab capture, and the meeting films the call's window as
    the desktop card does. The panel holds everything the popup did: on a call tab Record this
    meeting? (With video / Audio only, Always record), In the room (Record meeting / Record
    conversation), Recent (each opens the recordings tab), the gear's Settings (ask to record
    calls, Always record, Fix my spelling, the site switch "Fix spelling and Autowrite on
    <host>"), and while recording the status row and the lines; the top-right icon hides it and
    the toolbar icon carries a 7 px red dot meanwhile. No dots inside the panel (pick 1C, 10 Dec
    2026): REC or PAUSED, the clock and the meter say it records, and an app that isn't answering
    gets its own view (Open SigmaFlow). The panel stays its black while recording (2A); the notes
    card's glass, drawn flat, read as a page still loading.
  - **Ask** (same day; Paper Explorations, "Browser extension: Ask", Ask / Answer): a question
    box at the panel's foot, answered by the Styles page's engine (`Support/RecordingsChat.swift`,
    `ask.start` / `ask.part` / `ask.stop`). `AskSources` picks up to six recordings by search's
    meaning index (only when its model is already loaded, never waited for) and the question's
    words, the two newest first when it says last, latest, today or yesterday; each is given
    whole when it fits, else the lines around its moments, else (newest, nothing matching) its
    start and end. Recordings are R1, R2; the model cites `[R2 12:02]`, the panel strips those
    and lists the moments under the answer, each opening its transcript at that time. Apple gets
    3,200 characters with Tamil lines left out (it refuses Tamil); any engine told the text is
    too long is asked again with half. Follow-ups carry the last four turns; the chat lives in
    `chrome.storage.session` until the browser closes. The foot says the engine and "on this
    Mac" or "with your key". `SigmaFlow --ask-check "QUESTION" [--engine ...]` answers from the
    real folder and prints what it read.
  - **With video films only that tab.** The background asks `tabCapture.getMediaStreamId` on the
    popup's click (Chrome needs the invocation), `offscreen.html` records it as MP4 (HEVC, else
    H.264 level 5.2, 20 Mbit/s, since 3 Dec 2026) at exactly twice the tab's page size, at most
    4K (`filmSize`): asked for exactly that, Chrome draws the page at that scale while filming
    (tested in Chrome 147, `devicePixelRatio` 1 became 2), where a looser limit films it at its
    page size, 800 by 440 with none. A tab resized mid-call is letterboxed. It goes in
    1 s pieces (`film.begin`, `film.chunk` base64, `film.still`, `film.end`) and keeps stills by
    the app's rule; `BrowserFilm` writes `<id>.tab.mp4` in staging, and `MeetingMovie.make` lays
    it at its offset against the sound. Sound is the app's own mic and call tap as always. This
    closes the 12 Nov tab leak for browser calls recorded from the popup; the desktop card's With
    video still films the window. Tested 30 Nov: Chrome 147's MP4 opens in AVFoundation and
    joins at an offset. Always record starts sound only (no click, no tab capture).
  - **Live lines for a meeting** are two `NotesTranscriber`s, the mic and the call tap
    (`SystemAudioTap` now has `onAudio` and `isPaused`), merged by time; only for a meeting
    started from the browser (`live: true`). Each side numbers its lines from 0, so the merge
    gives them their own ids (mic even, call odd, `MeetingSession.numbered`): sharing ids, the
    side panel drew two lines in one row, which flickered and lost lines (9 Dec 2026). A mic
    line that mostly repeats the call side's words at that moment is echo and is left out of the
    live view (`isEcho`, 60% of its words); Stop's `withoutEcho` still does the saved transcript.
    `MeetingSession.togglePause` pauses both files and
    the film. A conversation started from the browser runs without the desktop card
    (`NotesSession.start(showPanel: false)`).
  - **Calls:** with an extension connected, `CallPrompter` first asks it `call.which`: Always
    record for the site starts at once, Ask to record calls in this browser off says nothing,
    otherwise the desktop card as before.
  - **Files reach the tab through `Support/RecordingServer.swift`**: HTTP on 127.0.0.1 at a
    random port, a per-launch token in every address, only files inside the SigmaFlow folder
    and the staging folder (a live recording's photos and screenshots, for the side panel),
    byte ranges for seeking. Native messaging carries at most 1 MB to the browser per message.
  - The helper now starts SigmaFlow for the popup's Open SigmaFlow when it isn't running
    (`launch`, the one frame it reads itself). `openApp` takes a `page`.
- Safari needs an app extension built in Xcode; Firefox needs its own manifest. Neither is done.
- **In Figma** (13 Nov 2026): Screens 9.18 and 9.19 (Connections, Your browser), Overlays O8
  (the one-time card, the toolbar card in three states, Autowrite with the scan corners) and the
  component set Browser toolbar card. See docs/figma/README.md.

### iPhone app

21 Dec 2026, Paper Explorations "iPhone app, version 1: meetings, 1A 2A 3B 4A picked" (the
options not taken are on its Archive page). Version 1 is Meetings only: record in the room, Record
the big button at the foot (1A), the words shown as they're said (2A), transcribed on the phone like
the Mac, each meeting sent over Wi-Fi to the running Mac app, which files it in ~/SigmaFlow/Meetings;
the first send waits for Allow on the Mac (3B), and the phone keeps the sound as well as the words
(4A). No iCloud. Keyboard dictation comes later; calls can't be recorded on iOS.

- **Its own Xcode project, `iOS/SigmaFlow iPhone.xcodeproj`**, hand-written with a synchronized
  folder (`iOS/SigmaFlowPhone/`): a new Swift file there is in the build with no project edit.
  `make ios` builds for the simulator, `make ios-run` installs and launches it; derived data sits in
  the build cache. Swift 6, main actor by default: anything the audio thread runs is made in a
  `nonisolated` function (`PhoneRecorder.tap`), or Swift's isolation check traps on that thread.
- **Shared with the Mac by reference, never copied**: `Sources/SigmaFlow/Meetings/MeetingNaming.swift`
  (split out of MeetingFiles.swift for this; Foundation only, keep it so), the fonts and the painting.
  Only the Carbon icons are copies, in the asset catalog. The tokens in `DesignSystem.swift` mirror
  `DS` by name.
- **A phone meeting is the Mac's folder**, `Documents/Meetings/<yyyy>/<MM Month>/<name>/<name>.m4a`
  (in the Files app under SigmaFlow), recorded into `Application Support/Recording` and moved at
  Stop, in `MeetingRecorder.fileSettings`' format: sending one is moving a folder.
- Built so far (21 Dec 2026): the list, recording with pause, the timer and meter, filing. Not yet:
  live words, transcription (FluidAudio), the transcript and player, sending to the Mac and its
  receiver (which PRIVACY.md must describe in the same commit), the Live Activity, search and settings.
- The simulator's microphone can't be reached from a shell launch (`AURemoteIO` times out and
  aborts), so `-recordCheck SECONDS` in a debug build records that long on a device and writes a
  test tone through the same writer in the simulator.

### Snippets

`Snippets/SnippetStore.swift` — a trigger phrase → saved text, matched whole-phrase and
case-insensitively anywhere in the utterance. It is a pipeline stage, not a UI feature; see the
ordering invariant above.

### Persistence and the MCP helper

`~/Library/Application Support/SigmaFlow/`:

```
dictionary.txt          plain text, file-watched so hand edits and the UI stay in sync both ways
runs.jsonl              only dictations waiting while the SigmaFlow folder can't be found (see Dictations below)
runs before the SigmaFlow folder.jsonl   the history as it was before the 19 Oct 2026 move, kept until Gokul says it can go
snippets.json           trigger → text
typed-words.json        words typed by hand per day, for Insights' Today card; counts only
Recording/              a meeting while it records (mic, plus <id>.call.m4a, or live notes' <id>.photos/
                        and <id>.screens/);
                        moved into ~/SigmaFlow at Stop
Search/                 search's index, a rebuildable cache (see Search above)
Models/                 IndicConformer, EmbeddingGemma2, Gemma4E2B, MLX kernels
browser.sock            the browser extension's helper connects here (see Browser extension)
Browser Extension/      a copy of the extension for a browser to load until it is on the store
```

Meetings themselves live in the user-visible `~/SigmaFlow/Meetings/` (see Meetings above).

**Dictations live in the SigmaFlow folder too** (19 Oct 2026,
[docs/mockups/dictations-folder.html](docs/mockups/dictations-folder.html), picks 1B 2A 3A 4A; 2A on 20 Oct):
`~/SigmaFlow/Dictations/2026/10 October.md`, one Markdown file a month, newest day first, each
day a `| Time | Dictation |` table (files from 19 Oct with a Length column are still read, by header) (`Support/DictationFiles.swift`), and beside them the
hidden `Dictations/.dictations.jsonl`, the old runs.jsonl format (id, timings, model,
corrections), appended per dictation and rewritten for a delete or a followed edit. That file
is what RunStore, Insights, export and SigmaFlowMCP read; `RunLog.runsURL` names it.
- **Hand edits come back (3A).** Before any month is written, its file is read back
  (`RunLog.loadTakingHandEdits`) and the words of each row, matched in order by day and time,
  replace the dictation's; also on app activation. Only words can be edited: a row deleted or
  changed beyond its words is written back. Keep the format round-trippable.
- **The move** (`RunLog.settle`, at launch and on Change / Find it): dictations in the app's
  `runs.jsonl` join the folder's, verified by id before the waiting file is let go; the first
  time it is renamed `runs before the SigmaFlow folder.jsonl` and kept. While the folder is
  missing, `runsURL` is that waiting file. Changing to a folder without dictations takes the
  history along; the old folder keeps its copy.

A stale `dashboard.html` may sit beside them from before September 2026; nothing reads or
writes it any more. Models live under `Application Support/FluidAudio/Models/`.

`Support/DataPortability.swift` exports five of these (transcripts, dictionary, snippets,
styles, settings) as a folder you can carry to another Mac, and imports it merging or
replacing. The Anthropic and OpenRouter keys stay in the Keychain and are deliberately
not exported; models are re-downloaded on the other side.

`SigmaFlowMCP` is a second executable — no AppKit, no FluidAudio — that Claude Desktop
launches over stdio and that reads `runs.jsonl` to answer questions about past dictations.
Since 16 Oct 2026 (Gokul: "maximum context") it also reads every meeting and conversation in
the SigmaFlow folder (`Sources/SigmaFlowMCP/Recordings.swift`): `list_recordings`,
`search_recordings` (matching lines with the lines around them), `read_recording` (the whole
transcript, or a stretch by time, pictures placed at their moments, then an index of them)
and `get_pictures` (photos and screenshots as image content, up to 8 a call, at most 1568 px).
It finds the folder through the app's `sigmaFlowFolderPath` preference
(`CFPreferencesCopyAppValue`), falling back to ~/SigmaFlow, and parses the .md itself; keep
it in step with `MeetingMarkdown` when the format changes. Claude Desktop reads the tool list
when it starts, so new tools need a restart of Claude Desktop. Since 16 Oct 2026 `initialize`
also sends `instructions` (`main.swift`), a briefing Claude reads before every chat: what the
three kinds of record are, that speaker numbers are per recording and the user isn't labelled,
that attribution can be wrong, Tamil in Tamil letters. Chosen over a Claude skill because it
ships with the app and needs no install. It describes the data, so it changes with it.
`Support/ClaudeConnection.swift` (an `@Observable` singleton) adds it to Claude Desktop as an
extension: it writes `Application Support/SigmaFlow/Claude/SigmaFlow.mcpb` (manifest 0.4, a binary
server with an absolute path, the screenshot from `Resources/ClaudeExtension/`, a made-up meeting)
and opens it with Claude, which installs it with no restart; Claude's "not verified" warning shows
once. An old `claude_desktop_config.json` entry still counts as connected and is removed once the
extension is in (that file needs a Claude restart, and nobody quits Claude).

**Ask Claude** (23 Oct 2026, [docs/mockups/ask-claude.html](docs/mockups/ask-claude.html), picks
1B 2A 3C 4C; Figma 3.21 to 3.24, 4.23, 4.24; `UI/AskClaude.swift`), tried and passed by Gokul
27 Oct. Two places, two jobs: Meetings and Conversations carry `ClaudeAskBar` at the foot of the
page until Claude has SigmaFlow (one click, for every recording; gone for good after, nothing when
Claude isn't installed), and every transcript has Ask Claude beside Play, whose first click adds
SigmaFlow. Its questions are copied with the recording's name and Claude opens on a new chat
(`claude://claude.ai/new?surface=chat`; without `surface=chat` it may open in Cowork). Not `?q=`:
Claude prefills it but shows a red caution banner every time, so the question goes by the
clipboard. Untested: Disconnect with the extension re-opens the .mcpb, assuming Claude's page for
it offers Uninstall. It deliberately
redeclares its own minimal `Transcript` type rather than depending on the app target; keep it
that way. The Makefile signs it *before* the enclosing bundle — an unsigned nested Mach-O
invalidates the app signature, which costs Accessibility, which kills every hotkey silently.

### Dictionary vectors

`Tests/SigmaFlowDictionaryTests/dictionary-test-vectors.json` is the specification for
correction behaviour. Change vectors first, watch the test go red, then fix the code.
Its `learningCases` are the other contract in the same file: which edits `LearnedCorrection`
may offer as a rule and, mostly, which it must refuse. `LearnedCorrection` lives in the
platform-neutral target for exactly this reason — it is a heuristic, and CI can only gate it
there. Loosening it is how the Dictionary page fills up with rules nobody wanted.
Since 16 Nov 2026 it refuses one ordinary word for another ("bills" → "builds", Gokul: a rule
from a real-word slip is stupid): the app asks the Mac's spell checker per lowercased word,
the vectors' `ordinaryWords` list stands in for it. A capital the user added (`derry` → `Terry`)
still makes it a name, so learned names the dictionary happens to know keep coming.
The Windows port and its `shared/` vectors folder were removed in September 2026; do not
recreate either.

### Website

14 Nov 2026, live at <https://itsgrj.github.io/SigmaFlow/> (GitHub Pages, free). **Rebuilt on
27 Dec 2026 as one screen that teaches its own keys**, from the Paper file "SigmaFlow Website",
page "Website, keyboard hero, brutal and plain (27 Dec 2026)" (boards 1 to 8, light, notices,
phone; build only what is drawn there). `site/build.sh` copies the files with the fonts and the
icon; `make site` builds into the build cache, `make site-preview` serves it on localhost:8765,
and `.github/workflows/pages.yml` publishes on every push to main that touches `site/`. Never
publish `docs/` itself: every mockup would get an indexed URL.

- **No build step, no libraries.** `index.html`, `site.css`, `keyboard.js`, `ascii-trail.js`,
  `demo.js`. `site/linear.html` and `scenes.*` are the earlier draft, kept but unlinked.
- **The keyboard is componentry.dev's MacKeyboard** (MIT, `site/vendor/componentry-LICENSE.txt`),
  ported class for class from its React and Tailwind source into `keyboard.js` and the `.mk`
  rules. Keep it exact (Gokul asked twice): its quirks stay, such as bottom-row modifiers that
  show only their icon and a caps lock key that never lights. The one addition is the pointer
  under it, outside the component. Dark by default, as componentry's site shows it.
- **The headline is a text field.** The try-it follows the app's key grammar: a hold types on
  release, under 300 ms is a tap, two taps within 350 ms go hands free until the next tap, Right
  ⌥ at release (or let go in the last 250 ms) is Power mode and sends, Esc cancels. While
  listening, the field steps back and the app's own HUD (REC, LOCKED, REC IN POWER MODE,
  WRITING, notices) shows above the keyboard. After each step the line under the field names the
  next key and the pointer moves to it; the demo ends at Power mode with the download. Autowrite
  and styles are named, not demoed: a static page has no AI model.
- **With SigmaFlow running, the app does the typing** (28 Dec 2026, Gokul's first try in Chrome:
  nothing landed). The app's tap swallows Right ⌘, so the page never sees the key, and with no
  text box focused the app copied the words. An unseen `<textarea class="field-input">` lies over
  the headline and keeps the focus; what lands in it is drawn as the headline, a dictation (two
  words or more at once) moves the page a step, and Return sends. Keep it focusable and on top.
- **Speech is the browser's own** (Web Speech API): Chrome sends the sound to Google, Safari to
  Apple, Firefox has none (NOT IN THIS BROWSER). PRIVACY.md's "The website" says so; keep it
  true. The page keeps nothing but the theme choice.
- **The background is Gokul's `asciiTrail`, used as it is** (`ascii-trail.js`, standard
  settings). Text on the page carries `data-ascii-clear`; `demo.js` sends a scroll event when
  text changes size so the trail's mask follows.
- **Phone**: one on-screen Right ⌘ to press and hold, then "open this page on your Mac".
- **Short windows**: the keyboard keeps componentry's 800 to 1024 px and is scaled as one piece
  (`zoom`, down to 0.6), measured on load and resize only. Under 820 px tall (28 Dec 2026, Paper
  boards S1 and S2) the HUD gives up its own 126 px room and floats over the foot of the field,
  which dims whenever a HUD shows (`hud-on`, notices too), so a 1280×700 window fits every
  step but the end, which scrolls about 40 px there (checked live; a `file://` load lacks the
  web fonts, wraps the line under the field and reads worse).
- **Check a change** with `index.html?demo=STATE` (idle, listening, holding, writing, typed,
  handsfree, typed2, power, sent, blocked, unsupported, nothing; `&theme=light`), screenshotted
  with Playwright's headless shell. Real speech can only be checked in a real browser.

## Design system

[UI/DesignSystem.swift](Sources/SigmaFlow/UI/DesignSystem.swift) (`DS`) holds every color,
size, radius, duration and material token. **Views must not contain literal values** — add a
token instead.

The direction since 10 Oct 2026 is **Geist on a native Mac frame** (this paragraph described the
earlier monochrome system until 28 Nov 2026, when the Paper file was built from the code and the
drift showed): Vercel's Geist dark gray scale is the whole palette, dark only. The *Death of
Socrates* sits behind every page in colour under `paintingScrim` (black at 58%), with glass
surfaces over it (`DS.Color.glass`, cards radius 8, controls radius 6, the window 11, the overlay
12). Geist Pixel Square is the only text face, the wordmark included (one solid "Sigmaflow";
the Circle shape once meant for "flow" never rendered, and on 28 Nov 2026 Gokul kept the solid
look and the code was made to say so); Geist Mono carries paths and counters. Pixel has one
weight, so emphasis reads through ink, never weight. No gradients, nothing blinks. **A number
that changes while it shows sits in a `SteadyNumber`** (10 Dec 2026, Gokul: labels shook beside
timers and percentages): Geist Pixel has no tabular figures, so `.monospacedDigit()` does
nothing, and each tick resized the text and pushed its neighbours. `Readout` and `ProgressLine`
already use it; a new timer, count or percentage must too (the extension: `steadyText`). The one
colour is the live audio meter's green; Insights borrows GitHub's greens for its squares and
nothing else. One exception, Gokul's (30 Nov 2026): the silver update badge's liquid metal moves
(see Updates), so it is the one thing in the window that does.

`UI/MainWindow.swift` is the shell: nine pages in the reviewed order — Models, Dictations
(called Transcriptions until 19 Nov 2026; the code, `Section.transcriptions`, `TranscriptionsPage`
and `--pages transcriptions/...` keep the old name),
Meetings, Conversations, Dictionary, Snippets, Styles, Autowrite, Settings — each its own file (`DictionaryPanel.swift` and
`SettingsWindow.swift` keep their old names), each an IBM Carbon icon in the sidebar. Add a
page by adding a `Section` case there; nothing else routes. The last page and the open tab of
each page persist in `Settings.lastPage` / `Settings.openTabs`, but only within a run: since
19 Nov 2026 (Gokul) every launch after the first opens on Transcriptions, Insights
(`applicationDidFinishLaunching`). The first open still lands on History (8E), and a recording
opened with the launch still brings Meetings forward.

**Words follow [docs/copy-voice.md](docs/copy-voice.md)** (19 Oct 2026, Gokul: written the way
tryvoiceink.com is written). Say what the person gets, in plain words, with SigmaFlow doing
the work. How much text a screen carries is still screen by screen.

**No page scrolls as a whole** (Gokul, 16 Oct 2026, the rule Meetings set). A page with tabs
uses `PageScroll { header and TabStrip } content: { … }`, so only what is under the strip
scrolls. A list page uses `ListPage`: its header, search and the card's editor stay put, and
the rows scroll inside the card through `CardScroll`. A new page follows one of the two.
Every scroll view takes `.scrollEdgeFade()`: the content fades out at an edge with more
beyond it (Gokul asked, 16 Oct 2026). It fades the content, it paints nothing, so the
no-gradients rule still holds.

**The design lives in Paper.design** (since 28 Nov 2026, Gokul bought it to replace Figma): the
file "SigmaFlow for Mac" (id `01M8F5H1CS0853NZ8EJ8X0NE3P`, team SIGMA, folder Projects ›
SigmaFlow), built fresh from the app's code and renders rather than imported, to a professional
standard: tokens named after `DS`, masters for every primitive and pattern, screens named
Page / Tab / State, only what ships. A change to how the app looks or behaves is drawn there
first, then the code follows; when they disagree, update whichever is behind before anything
else. How it is built, its ids and its rules: [docs/paper/README.md](docs/paper/README.md).
Paper's fonts need `python3 Tools/paper-fonts.py` once per Mac. The Figma file "[ SIGMAFLOW ]"
(`ucHDq8KTA5W3xmG1ssf1mX`, [docs/figma/README.md](docs/figma/README.md)) is frozen history; the
"Figma 3.21"-style references elsewhere in this file point into it. The earlier file
"SigmaFlow 1.0" (`TX8R9zWm5H3YS9WaqO3JBJ`, drawn by `docs/mockups/figma/`) is older history. Page furniture
(`PageHeader`, `TabStrip`, `SearchBox`, `ListToolbar`, `EditorRow`, `PopupButton`,
`GrowingTextArea`, `GaugeLine`, `ProgressLine`, `CopyButton`) lives in `UI/Equipment.swift`.

Where things moved on 10 Oct 2026: the rewrite engine and its key are on the Styles page
(Custom styles tab), the learning switch is in the Dictionary footer, cleanup is one popup
in Settings, and Settings has three tabs (Dictation, Connections, Your data). Nothing shows
a toast or an engineering fact. Learned rules do carry the LEARNED tag, with Delete all
learned at the card's foot on the right (28 Nov 2026, moved there from under the switch on 30 Nov): the guardrails above and pick 08 of the
browser autocorrect mockup asked for both, and the page had drawn neither. Since 13 Oct 2026 Your data opens with the
SigmaFlow folder card (the path opens Finder, Change re-points it); its old "Show the folder"
button, which opened the hidden Application Support folder, is gone.

**Comparing a build against the Paper file:** screen recording is not granted to the
shell, so the app draws itself.
`/Applications/SigmaFlow.app/Contents/MacOS/SigmaFlow --snapshot-dir DIR --pages models,styles/custom`
writes `DIR/<page>[-<tab>].png` at 1160×760 through SwiftUI's `ImageRenderer` and quits;
`--snapshot-size 980x620` draws at the window's minimum instead, which is where a page
built for the 1160 width breaks first.
Text fields and switches render as the renderer's yellow stand-in and the sidebar loses its
vibrancy; everything else is the real layout. Pages lay out flat (no scroll view) in that
mode via `\.isSnapshotting`, and lists show `DS.Material.snapshotRows` rows.

> AGENTS.md may still describe the monochrome system. `DS` remains the source of truth.

## Docs that have drifted

- README was rewritten for going public on 21 Oct 2026
  ([docs/mockups/readme-public.html](docs/mockups/readme-public.html), picks 1A 2B 3B 4A 5B):
  centred icon and name, coloured shields.io badges, one Download for Mac button, GPL v3. The
  button downloads `releases/latest/download/SigmaFlow.dmg` directly (27 Oct 2026), so every
  release must carry the installer under exactly that name, as `make dmg` writes it. The
  Homebrew line came out on 27 Oct 2026: the tap `itsgrj/homebrew-tap` was never made, so the
  command failed; put it back with the tap.
- **The README shows every feature as a moving picture the app drew itself** (28 Oct 2026,
  [docs/mockups/readme-showcase.html](docs/mockups/readme-showcase.html), rounds 1 to 5):
  picture on the left, words on the right (`align="left"`, then `<br clear="left">`), in three
  groups, then the AI-ready folder and the local models. Examples are sales, marketing and
  developers' work, all made up (Northwind, Maya Chen, Vercel, Q1 launch). Gokul caught hand-drawn
  pictures not matching the app, so `SigmaFlow --readme-frames DIR [--scenes a,b]`
  (`Support/ReadmeFrames.swift`) plays each scene through the real overlay, cards and pages,
  driven by the `stageForPicture` hooks, over a made-up SigmaFlow folder in the temp folder
  (the real one is never read), and writes `docs/readme/<scene>.png` as animated PNGs
  (`Support/AnimatedPNG.swift`, changed rectangles only). Run it from the staged build with
  `lastPage` set away from styles; it shows on screen for about two minutes. Redraw only the
  scenes a change touches: git keeps every copy (about 22 MB for all eleven). What a dictation
  lands is the real rule cleanup and dictionary, never a sentence written by hand.
  `SigmaFlow --cleanup-check "TEXT" …` prints what both cleanups make of a line; tested 28 Oct,
  Smart cleanup kept "five, no, ten" and "Tuesday, actually Wednesday" as said (only its own
  prompt's example worked), so the README does not claim changing your mind mid-sentence.
  Icons are Carbon SVGs in `docs/readme/icons/`, a `-dark` and `-light` copy behind `<picture>`.
  The three promises under the banner (Free and open source, 100% privacy, Wherever you type;
  never "app", which reads as a phone app) are a still the tool draws, `--scenes promises`.
- **Public since 27 Oct 2026, from a fresh start** (Gokul's pick). The 190 commits before it
  held colleagues' names, work topics and a work email in old mockups, so they live only in the
  private `itsgrj/SigmaFlow-history` (remote `private`, local branch `history`); the public
  `itsgrj/SigmaFlow` begins with one commit of the cleaned tree. Commit hashes quoted in this file
  or in old notes from before that day are in the history copy. Mockups stay public: anything
  real in a new one (a colleague, a customer, a work topic, the work email) is replaced with a
  made-up stand-in before it is committed, the way picture search's Kettle and Brewly are. Its pictures live in `docs/readme/`
  (`icon.png` is the app icon masked the way the Dock rounds it). CONTRIBUTING.md,
  CODE_OF_CONDUCT.md (no contact email, Gokul's call: reports go through GitHub) and LICENSE
  sit beside it, which is what gives GitHub its tabs above the README. The README is for
  people using SigmaFlow and points here for architecture; the developer notes it used to
  carry moved to CONTRIBUTING.md.
- **The app icon is `Resources/AppIcon.icns`**, Gokul's gradient sigma; `AppIcon.iconset` is
  the same picture as PNGs. `Tools/makeicon.swift` and `make icon` drew an older flat sigma and
  would have overwritten the real one, so both were retired on 21 Oct 2026. A new icon means
  a new .icns from Gokul, then the iconset and `docs/readme/icon.png` redone from it. Note the app is a regular app (`LSUIElement` false,
  `.regular` activation policy) with the menu bar item as a secondary surface — some older
  prose elsewhere calls it a menu-bar accessory.
- `_to_delete/` was deleted in the September 2026 cleanup; the removed `WisprReader` /
  `WisprTrigger` files live only in the 29 Aug 2026 commit.

## Environment notes

- Bundle ID `com.grj.sigmaflow`. Not sandboxed by design — a `CGEventTap` and system-wide AX
  access are both impossible inside the App Sandbox.
- Never run the `.app` from this folder; `make install` puts the live copy in `/Applications`.
- `log` is shadowed in this shell. Use `/usr/bin/log show --predicate 'subsystem == "com.grj.sigmaflow"'`.
- `tccutil reset Accessibility com.grj.sigmaflow` — **always with the bundle ID**; a bare
  reset wipes every app on the machine.
- `CFBundleShortVersionString` is `1.3.16`, `CFBundleVersion` 27, since 31 Dec 2026 (1.0.0 was the
  first public build, 1.0.1 on 28 Oct, 1.1.0 on 12 Nov, 1.2.0 on 13 Nov, 1.3.0 on 17 Nov, 1.3.1 on 19 Nov,
  1.3.2 on 20 Nov, 1.3.3 on 26 Nov, 1.3.4 on 30 Nov, 1.3.5 on 1 Dec, 1.3.6 on 2 Dec, 1.3.7 on 3 Dec, 1.3.8 on 5 Dec, 1.3.9 on 7 Dec, 1.3.10 on 8 Dec, 1.3.11 on 8 Dec, 1.3.12 on 10 Dec, 1.3.13 on 20 Dec, 1.3.14 on 28 Dec, 1.3.15 on 31 Dec); the sidebar foot reads it. Raise both for every release.
