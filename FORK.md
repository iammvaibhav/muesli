# Vaibhav's fork of muesli

Branch `vaibhav/main` is an upstream release tag plus the commits below.
`origin` is `iammvaibhav/muesli`, `upstream` is `Muesli-HQ/muesli`. `main` mirrors upstream and never gets fork commits.

## What differs

| Feature | Main files |
|---|---|
| Aside (`at.studio.AsideBrowser`) counts as a browser in meeting detection | `MeetingDetector`, `MeetingCandidateResolver`, `BrowserMeetingActivityCollector`, `MuesliSettingsOptions` |
| "Press to toggle" works with a lone modifier: Fn, left or right Command, Option, Control, Shift | `HotkeyMonitor` (`modifierTapToggles`), `GlobeKeySetting` |
| Several dictation shortcuts, each with its own recording mode, model, language and script | `DictationShortcut`, `DictationHotkeyGroup`, `MuesliController+DictationShortcuts`, `ShortcutsView` |
| Call prompt after 1 s, again after rejoining, and not hidden by dictation; optional automatic recording of detected calls | `MeetingMonitor`, `MeetingMediaSessionTracker`, `CallAutoRecordState`, `MuesliController` (`autoRecordDetectedCallIfNeeded`) |
| Models on your own OpenAI-style transcription server, next to the local ones | `TranscriptionServer`, `TranscriptionServerSettingsView`, `TranscriptionRuntime` (`route`) |
| Dictation is typed into iPhone Mirroring (real keys) and BlueStacks (text events), which ignore a simulated Command-V | `GuestAppTyping`, `PasteController` |
| Own app identity, updater off, no telemetry | `scripts/build-fork.sh`, `scripts/fork-import-data.sh` |

Rules for the lone modifier: it acts on release, only if no other key, media key, click or modifier came in between, and only within 0.5 s. Stopping follows the same rules. Upstream declined this gesture (issue 542, PRs 524 and 543) because an accidental tap can start a recording, so expect it to stay a fork feature. The several-shortcuts part follows the idea of upstream PR 610 (issue 596), which has no model per shortcut. If upstream merges it, move the fork onto it.

The main shortcut uses the app's own dictation settings. Additional shortcuts are stored in `config.json` under `additional_dictation_shortcuts`. Their models load after the main one and stay loaded. Two models of the same engine (for example Cohere Transcribe 2 and its Nano version) share one slot and reload on every change of key. Different engines, such as Bodhan and Cohere, stay ready together.

## Automatic recording of calls

Off by default: Settings → Meetings → Recording → "Auto-record detected calls". It starts only when the app reports a connected call to macOS (Zoom, Teams, Webex, and browsers through WebRTC). A website that merely uses the microphone gets the prompt, never a recording. Each call starts once; stopping it or dismissing its prompt keeps it off. Leaving for two seconds or more makes the next join a new call.

## Transcription server

Settings → Dictations → Transcription Server takes the address and the key, which are stored in Keychain. Its models then appear in every model menu with "(server)", so each shortcut can use either kind. `muesli-cli transcribe --model server-indic-flex` uses the same server. If a request fails, the app uses an installed local model for the same audio. The model list is fixed in `TranscriptionServerModel`; add new server models there and in `NativeFileTranscriptionModel` and the CLI's `TranscribeModel`.

## Build and install

Needs Xcode with the Metal toolchain, `brew install xcodegen`, and an Apple Development certificate in the login keychain.

```bash
./scripts/build-fork.sh
```

Upstream asks for Xcode 26.6. Older versions compile the engines' Metal sources instead of copying them, so `build_native_app.sh` leaves them out of the Xcode build and copies them itself. Drop that change once this Mac has 26.6.

Set `MUESLI_INSTALL_DIR` to build into another folder while the app is running.

This installs `/Applications/Muesli.app` with the official name and icon, but its own identity (`com.muesli.fork`) and data (`~/Library/Application Support/MuesliFork`). The script refuses to replace an official install. The same certificate signs every build, so macOS permissions survive rebuilds. If the certificate changes, macOS asks for them once more.

- Updater: the Sparkle feed is empty, which switches it off.
- AutoType is left out so that no second input method gets registered. Set `MUESLI_INCLUDE_AUTOTYPE=1` to include it.
- iCloud sync needs upstream's developer profile and does not work in this build.
- Downloaded speech models live in shared folders and are not downloaded again.

Never run the official app and the fork together: both react to the same keys.

## Move the data over

Quit muesli, then:

```bash
./scripts/fork-import-data.sh
```

It backs up the official data, copies it to the fork, and leaves the original in place. Add `--two-keys` to set Fn to Bodhan Flex (romanized) and right Command to Cohere Transcribe 2 Nano (English), both press to toggle.

## Go back

Quit the fork, move it to the Trash and install the official muesli from upstream's releases. Its data in `~/Library/Application Support/Muesli` and its permissions are unchanged. Dictations made in the fork stay in the fork's folder.

## Update from upstream

```bash
git fetch upstream --tags
git push origin upstream/main:main
git switch vaibhav/main
git rebase --onto vX.Y.Z <previous tag> vaibhav/main
./scripts/local-test.sh --filter "HotkeyMonitorTests|ModifierTapToggleTests|DictationShortcutsTests|ComputerUseSettingsTests|AppConfigTests|MeetingCandidateResolverTests|MeetingMediaSessionTrackerTests|CallAutoRecordStateTests|TranscriptionServerTests|MuesliCLITests|GuestAppTypingTests"
./scripts/build-fork.sh
git push --force-with-lease origin vaibhav/main
```

Use release tags without a `-preprod` or `-alpha` suffix. Read the release notes and the changes to `HotkeyMonitor.swift` and `finishStandardDictationStop` first: conflicts are most likely there. Anything in the dictation path that reads `selectedBackend` or `config` for a model or language must use `dictationBackend` and `dictationConfig` instead.
