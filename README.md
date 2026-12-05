# Murmur

A local voice dictation app for the Mac menu bar. Everything runs on this Mac: nothing goes to the cloud.

**[Download the latest release](https://github.com/Naymen21/murmur/releases/latest)** · **[Website and install guide](https://naymen21.github.io/murmur/)**

**Windows and Linux:** see [murmur-cross/](murmur-cross/) for the lightweight Rust version (same cleanup rules, version 1.0).

Needs macOS 26 or later on Apple silicon. The first time you open it, macOS asks you to confirm in
System Settings → Privacy & Security → **Open Anyway**, because the app isn't notarized yet.

- **Transcription:** [OpenAI Whisper](https://github.com/openai/whisper) by default (tiny, base, small or turbo; choose under **Speech Engine**), run by a small Python helper ([whisper_server.py](Resources/whisper_server.py)) that keeps the model loaded. Whisper is installed in `~/Library/Application Support/Murmur/whisper-env`. If it's missing, use **Install OpenAI Whisper…** in the menu. Apple's built-in `SpeechTranscriber` is also available as an engine.
- **Cleanup:** Apple's on-device language model (`FoundationModels`). It removes filler words, resolves self-corrections ("no wait, I mean…"), and fixes punctuation. You can pick a style: Clean, Formal, Casual or Bullet points. If Apple Intelligence is off, it falls back to rule-based cleanup.
- **Output:** the text is pasted into whatever app you're using, and your clipboard is restored afterwards.

## Use

| Action | How |
|---|---|
| Start/stop dictation | Tap **⌥ Space** |
| Push-to-talk | Hold **⌥ Space**, release to finish |
| Cancel | **Esc** while recording |
| Settings, history | Click the waveform icon in the menu bar |

Pick any shortcut in **Settings → General** (Murmur checks it doesn't clash with anything), or turn on double-press for 🌐, right ⌘, right ⌥ or ⌃. Names and terms go in **Dictionary**.

## Build from source

```bash
./scripts/install.sh    # build, install to /Applications, relaunch
./scripts/package.sh    # build dist/Murmur.dmg and dist/Murmur.zip for a GitHub release
```

The website lives in [docs/](docs/) and is served by GitHub Pages.

## Permissions

- **Microphone:** macOS asks the first time.
- **Accessibility:** needed to paste for you (System Settings → Privacy & Security → Accessibility). Without it, the text is just copied to the clipboard.

The app is ad-hoc signed, so after each rebuild you may need to turn Murmur off and on again in the Accessibility list.

## Build

Requires macOS 26 and the Xcode Command Line Tools.

```bash
./build.sh                 # produces Murmur.app
open Murmur.app
./Murmur.app/Contents/MacOS/Murmur --test some-audio.m4a           # Apple Speech + cleanup on a file
./Murmur.app/Contents/MacOS/Murmur --test-whisper some-audio.m4a small   # Whisper + cleanup on a file
```

## Signing, and why permissions now stick

macOS remembers Accessibility and Microphone permission by the app's signature. Ad-hoc signed
builds get a new signature every time, so macOS forgot Murmur after each rebuild.

`build.sh` now signs every build with the same certificate:

- **On your Mac:** a self-made "Murmur Local Signing" certificate, created automatically in your
  login keychain on first build (`scripts/setup_signing.sh`). Grant Accessibility once and it
  survives every rebuild. `scripts/install.sh` builds, installs to /Applications and relaunches.
- **For a public release:** join the Apple Developer Program, create a "Developer ID Application"
  certificate, then build and notarize:

  ```bash
  SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build.sh
  ditto -c -k --keepParent Murmur.app Murmur.zip
  xcrun notarytool submit Murmur.zip --keychain-profile murmur-notary --wait
  xcrun stapler staple Murmur.app
  ```

  Each person grants Accessibility once. Updates signed with the same Developer ID keep it.

## License

MIT. See [LICENSE](LICENSE).
