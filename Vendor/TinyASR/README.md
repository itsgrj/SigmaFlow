# TinyASR, pinned and patched

One build of Telegram's TinyASR (speech recognition, Rust with a C API, Apache 2.0, `LICENSE` here) for every
SigmaFlow surface: the Mac app and the iPhone app link `TinyASR.xcframework`; the website and the browser extension
load `wasm/`. The Mac app's TinyASR dictation engine uses it (CLAUDE.md, TinyASR); nothing else is wired in yet. The language packs are not vendored: they download at runtime, and
`models.json` lists them.

- **Upstream**: github.com/dkaraush/tinyasr, commit `c2e03f26442ab2e4b9e14c3919a85eede2f86d84` (29 Dec 2026,
  "Update README.md: Zipformer mention"), library version 10 (`tinyasr_version()`).
- **Patches**, applied in this order: `tdt-blank-peek.patch`, 55 lines added and 5 removed in `src/model.rs` and
  `src/file.rs` (below); `c-api-context-phrases.patch`, 54 lines added in `src/ffi.rs` and `include/tinyasr.h`
  (phrase biasing in the C API, below).
- **Rebuild**: `Tools/build-tinyasr.sh` (see below). Two runs give the same bytes (checked 31 Dec 2026); `SHA256SUMS`
  lists them.

## What the patch fixes

Most packs (35 of 38) decode with TDT: after a blank, the decoder jumps ahead by a predicted number of frames. On
conversational Indic speech those jumps hop over every frame where a word would fire, and beam search then prefers
the empty hypothesis. Upstream's file mode accepts the empty 20 s piece and moves on. On a 15 minute Tamil
conversation, shipped file mode at beam 4 wrote 10% of the reference's words.

The patch adds a `peek` mode: a blank may not jump over a frame where, for the same decoder state, a word beats blank.
File mode uses it only as a fallback, for a piece that came out with under one word per second of speech (and at least
1 s of it); it decodes that piece again with `peek` and keeps whichever version has more words. `Session` (live
mode) is unchanged. Upstream's own `full` / `search` keep their old behaviour; `full_peek` / `search_peek` are new.

Peek is a fallback, not always on, because on packs whose duration head is right (Bengali, Hindi) visiting the skipped
frames repeats tokens: Bengali went from 21.8 to 38.7% WER with peek always on.

Measured 30 Dec 2026 on eight 13 to 17 minute conversations (Bengali, Hindi, Malayalam, Marathi, Tamil x3, Telugu),
file mode, beam 4:

| | WER | Tamil (3 recordings) |
|---|---|---|
| shipped | 71.5% | 94.3% |
| patched | 44.8% | 53.6% |
| patched, Silero VAD segments of at most 8 s, each its own transcription | 42.7% | 51.0% |

For comparison, the app's meeting pipeline on the same three Tamil recordings: 53.0%. Read speech is unchanged except
FLEURS Tamil, 22.7 to 26.0% WER (22 clips): a read Tamil sentence can fall under one word per second, and then the
peek decode wins on word count. A tighter trigger, or choosing by score, would avoid that; not done.

Checked with this build (C API from Swift, 30 Dec 2026): FLEURS Tamil 26.0% and Spanish 3.2% WER, every transcript
the same as the earlier patched runs (one Spanish word differs in case, as it does with upstream's unpatched C build);
the three Tamil recordings in whole-file mode byte for byte the earlier patched output (53.6%); the 8 s segment
configuration byte for byte on Tamil_1 to 3 and Malayalam (Tamil 51.0%).

## Phrase biasing in the C API

Upstream's Rust API biases recognition toward explicit phrases (`Session::set_context_phrases`,
`Transcription::set_context_phrases`), but its C API only takes free text (`tinyasr_*_set_context`: a chat title,
description and caption). That text goes through an extractor that keeps 32 words, drops one-token words and drops
any word with a character that isn't a letter, a digit or an apostrophe, which includes the virama (्, ்): nearly
every Hindi and Tamil word. Through the free-text door, 10 dictionary terms rescued 0 of 6 missed Hindi and Tamil
words.

`c-api-context-phrases.patch` adds `tinyasr_session_set_context_phrases` and `tinyasr_file_set_context_phrases`
(`phrases`: an array of `n` UTF-8 strings, most important first; `score <= 0` for the default 1.3; `n == 0` clears),
declared in `tinyasr.h`. They call the Rust functions unchanged, so upstream's limits hold: the first 64 phrases, each
2 to 12 tokens of the language, used only by full-context passes at beam 2 or more. The wasm builds export them too
(the web crate builds with the `c-api` feature), which is why their bytes changed with this patch.

## Linking beside other Rust libraries

A Rust static library carries Rust's standard library, and some of its symbols are not name-mangled
(`_rust_eh_personality`). Two such libraries in one binary fail to link with a duplicate symbol: SigmaFlow for Mac
links FluidAudio's text processing, another Rust library. So the build script prelinks each slice into one object
(`ld -r -exported_symbols_list`, its own `-platform_version` per slice: `macos`, `ios`, `ios-simulator`) whose only
global symbols are `_tinyasr_*` and `_tinylid_*`; everything else is local, and `strip -x` then removes it. The C API
is unchanged and the libraries are smaller (2.9 MB to 2.2 MB on macOS).

## What is here

| Path | Bytes | What |
|---|---|---|
| `TinyASR.xcframework/macos-arm64/libtinyasr.a` | 2,231,872 | macOS 26, Apple silicon |
| `TinyASR.xcframework/ios-arm64/libtinyasr.a` | 2,198,776 | iOS 26 devices |
| `TinyASR.xcframework/ios-arm64-simulator/libtinyasr.a` | 2,192,704 | iOS 26 simulator on Apple silicon |
| `TinyASR.xcframework/*/Headers/` | 20,413 each | `tinyasr.h`, `tinylid.h`, `module.modulemap` (module `CTinyASR`) |
| `wasm/tinyasr.wasm` | 891,743 | browser, one thread, SIMD128 |
| `wasm/tinyasr-relaxed.wasm` | 886,965 | one thread, relaxed SIMD (Chrome, Firefox) |
| `wasm/tinyasr-mt.wasm` | 952,213 | threads (needs cross-origin isolation) |
| `wasm/tinyasr-mt-relaxed.wasm` | 947,285 | threads, relaxed SIMD |
| `models.json` | 19,049 | the 38 language packs, `tinylid.bin`, `silero_vad.onnx`, `tinypar.tpar` |
| `tdt-blank-peek.patch`, `c-api-context-phrases.patch`, `LICENSE`, `SHA256SUMS` | | |

Whole folder 10 MB; the xcframework 6.4 MB. Linked into an app, the library adds about 0.9 MB of code.

**Arm64 only.** SigmaFlow for Mac ships arm64 only (the installed app is `arm64`; MLX, which it already links, is
Apple silicon only) and needs macOS 26, so an `x86_64` slice would never run. The iPhone app needs iOS 26; the
simulator slice is arm64, which every simulator on an Apple silicon Mac is. Add `x86_64-apple-darwin` to the script's
target list if that ever changes.

**Using it from SwiftPM**: `.binaryTarget(name: "CTinyASR", path: "Vendor/TinyASR/TinyASR.xcframework")`, then
`import CTinyASR`. Tested with `swift build --build-system native`, the Makefile's build system, and linked into
SigmaFlow for Mac beside FluidAudio. The library is plain
static Rust: no frameworks to embed, nothing extra to sign. On iOS the same xcframework goes into the Xcode project.

**The browser**: the wasm files take the place of upstream's prebuilt ones beside its demo page (`web/index.html` at
the pinned commit); the page's workers and memory limits (64 MiB to 1 GiB) match these builds. Tested in headless
Chromium: all four load and transcribe, the same text as the native build at beam 1.

## Language packs: `models.json`

Hugging Face `TelegramMessenger/TinyASR`, revision `0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239` (29 Dec 2026). Download
URL: `https://huggingface.co/TelegramMessenger/TinyASR/resolve/<revision>/<file>`. Each entry has the `.gz`'s size and
sha256 as served, the unpacked file's size and sha256, its kind, and for a recognizer pack its language codes;
`by_language` maps each code to the packs that have it (English is in five). Packs are 30 to 40 MB gzipped. Every
recognizer also needs `silero_vad.onnx` (1.9 MB). All 41 hashes were checked against local copies. GitHub's copies of
17 files differ from Hugging Face's in the gzip header only (a file name and a time), so their gzip hashes differ
while the unpacked files are the same.

## Rebuilding

```bash
Tools/build-tinyasr.sh                          # fetches the pinned commit (about 1 MB), builds into the build cache
Tools/build-tinyasr.sh --source ~/src/tinyasr   # or reads the pinned commit from a checkout you have
Tools/build-tinyasr.sh --no-wasm                # Apple only
```

It needs rustup with `aarch64-apple-darwin`, `aarch64-apple-ios`, `aarch64-apple-ios-sim` and `wasm32-unknown-unknown`
(stable, built with rustc 1.101.0), the nightly the script names (`nightly-2026-12-30`, with `rust-src`, for the
threaded wasm, as upstream builds it), and Xcode (27.2 here). It says what is missing and installs nothing. It reads
only the pinned commit's tree, applies the two patches, builds release with the `c-api` feature, prelinks each Apple
slice with only the C API global, strips debug info and local symbols, and writes here. The threaded wasm builds print warnings that `atomics` is an unstable target feature; upstream's flags, harmless.
About 1.5 to 4 minutes on an M4 (cargo's targets in the build cache make reruns quicker), most of it the four wasm
builds.

To move to a newer upstream commit: change `PIN` in the script, check both patches still apply (upstream may have fixed
the bug, see whether `full_peek` exists, or exported phrase biasing itself), rebuild, rerun the checks above, and update this file and `models.json`'s
revision together.
