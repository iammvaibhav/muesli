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
| Meetings use 15 to 30 s pieces. Indic Flex handles Hindi, mixed speech and speech the Mac could not transcribe. | `MeetingPieceCutter`, `MeetingLanguageRouter`, `MeetingSession`, `scripts/convert_language_check.py` |
| Searchable list of all models of a Custom LLM service, for meeting notes and chat | `CustomLLMModelCatalog`, `CustomLLMModelList` |
| Chat about the meeting that is being recorded | `LiveMeetingChatContext`, `MeetingChatCoordinator` |
| The user's voice is loud enough in recordings of calls, and both sides are also saved apart | `MeetingMicrophoneLeveler`, `MeetingRecordingTracks` |
| Own app identity, updater off, no telemetry | `scripts/build-fork.sh`, `scripts/fork-import-data.sh` |

Rules for the lone modifier: it acts on release, only if no other key, media key, click or modifier came in between, and only within 0.5 s. Stopping follows the same rules. Upstream declined this gesture (issue 542, PRs 524 and 543) because an accidental tap can start a recording, so expect it to stay a fork feature. The several-shortcuts part follows the idea of upstream PR 610 (issue 596), which has no model per shortcut. If upstream merges it, move the fork onto it.

The main shortcut uses the app's own dictation settings. Additional shortcuts are stored in `config.json` under `additional_dictation_shortcuts`. Their models load after the main one and stay loaded. Two models of the same engine (for example Cohere Transcribe 2 and its Nano version) share one slot and reload on every change of key. Different engines, such as Bodhan and Cohere, stay ready together.

## Automatic recording of calls

Off by default: Settings → Meetings → Recording → "Auto-record detected calls". Zoom, Teams, Webex and browsers (WebRTC) report a connected call to macOS. Slack, WhatsApp, FaceTime and iPhone calls taken on the Mac do not, so there a call is an app that records and plays sound at the same time, twice within three seconds; the recording stops 15 seconds after both have ended (5 seconds after leaving a call in a browser). While the setting is on, these apps never show the prompt. A website that merely uses the microphone gets the prompt, never a recording. Each call starts once; stopping it or dismissing its prompt keeps it off. Leaving for two seconds or more makes the next join a new call.

## Both sides in a recording

While a call app uses macOS's voice processing on the built-in microphone (WhatsApp, FaceTime, some browsers), macOS gives every other app that microphone about 32 dB quieter. `MeetingMicrophoneLeveler` raises the user's side after echo cancellation, by up to 36 dB, from levels measured while the other side is silent. Transcription and the saved recording use the raised voice.

A call app can take the microphone away for seconds, mostly when the call starts or the audio device changes. Both sides are written one buffer after the other, so `CaptureGap` puts silence into such a gap, from the buffers' capture times, for the microphone (`MeetingSession`) and for the call (`CoreAudioSystemRecorder`). Without it, everything that follows is too early next to the other side, echo cancellation fails and speaker echo is heard as a second voice. What was said during the gap is lost.

Next to each saved recording, `MeetingRecordingTracks` keeps `<name>-microphone.m4a` (before echo cancellation, one constant gain) and `<name>-call.m4a`, about 15 MB per hour each. They are deleted with the recording.

## Transcription server

Settings → Dictations → Transcription Server takes the address and the key, which are stored in Keychain. Its models then appear in every model menu with "(server)", so each shortcut can use either kind. `muesli-cli transcribe --model server-indic-flex` uses the same server. If a request fails, the app uses an installed local model for the same audio. The app reads the model list from the server's `/v1/models` at launch and when it becomes active, so a new model appears without a new build. `TranscriptionServerModel` holds readable names for the known ones, others use the `name` the server gives; the CLI knows only those, in `NativeFileTranscriptionModel` and `TranscribeModel`.

The server keeps one model loaded. A request waits up to 90 seconds while the server still answers; if it stops answering, a local model takes over within 20 seconds.

Menu bar → Dictation Model → "Compare Server Models on Last Dictation…" shows what every server model makes of the last dictation (up to five minutes). Its audio is only in memory, and the saved dictation does not change.

## Media during a dictation

"Pause media during dictation" (on by default) pauses the player that Control Center shows and lets it play on afterwards, on speakers and headphones, never during a meeting recording. Since macOS 15.4 only Apple's own programs may read what is playing, so `SystemMediaPlayer` runs a small script in `osascript`, about 0.1 s, next to the recording. It sends "pause" and "play", never the play/pause key, which would start paused media. Media stays paused if the user played something in between or another player took over. Apps in a call are left alone: the known call apps, and any app that uses the microphone.

Only one player is paused, the one macOS lists as current. Sound outside Control Center (games, some web pages) goes on.

## Log of the dictation keys

`dictation-keys.log` in the support folder (up to 4 MB) has a line for each press and release of a dictation key or its twin on the other side, what muesli made of it and why, state changes, media pauses, and sleep, lock, secure input and input monitoring. `missed` counts modifier events of the keyboard that never reached muesli, `late` the milliseconds until one arrived. Other keys appear only as "another key".

## Escape

Escape cancels a dictation while it records or while its text is being made: nothing is pasted, and the indicator disappears. `DictationEscapeKey` takes Escape as a system hot key only for that time. A key listener is not enough: macOS sometimes leaves secure keyboard entry on after the Mac is unlocked, and then listeners get only modifier keys. `ioreg -l -w 0 | grep -o 'kCGSSessionSecureInputPID"=[0-9]*'` shows the process that holds it.

The recording of a cancelled dictation (from one second on) stays under "Recordings to recover" in Dictations. Only the last five cancelled ones are kept. Escape never touches a meeting.

## Language of meetings

Meetings are transcribed in pieces of 15 to 30 seconds, cut separately for the microphone and the call (`MeetingPieceCutter`): at the first pause of 0.4 s after 15 s, or at the quietest spot between 15 and 30 s when nobody pauses. Text therefore appears 15 to 30 seconds late; the live captions are not affected.

Settings → Meetings → "Transcribe Hindi on your server" picks the model of each piece (`MeetingLanguageRouter`). A small model (Anuvani-LID by CIIL, Apache-2.0) gives the highest probability of Hindi in any four seconds:

| Probability | Text |
|---|---|
| up to 0.5 | the meeting model on this Mac first; Indic Flex if the result is unusable |
| 0.5 to 0.8 | both models; the text with more distinct words |
| above 0.8 | Indic Flex, unless the other text has more than twice its distinct words |

The language check and both models hear the same speech. The voice detector must find a speech segment, not just one uncertain frame. Each stretch keeps up to 0.3 s on either side; longer gaps between these clips shrink to 0.5 s. Cohere's word times are mapped back to the recording. Indic Flex returns no times, so its words are spread over the original speech intervals.

**English audio can also go to the server** if the local model returns no usable text. Empty text, scripts other than Latin or Devanagari, and repeated loops trigger a retry. Indic Flex starts with `language=hi`, then tries automatic detection and English. If neither model produces usable text, each separate stretch gets its own local attempt and, if necessary, Indic Flex. A local model takes over when the server cannot be reached. “Retranscribe” with the meeting model or Indic Flex follows the same rules.

The model is not in the repository. `scripts/convert_language_check.py` makes `LanguageCheck.mlmodelc`, which belongs in `~/Library/Application Support/MuesliFork/language-check/`. `MeetingLanguageRouterTests` checks a real model when `MUESLI_LANGUAGE_CHECK_FIXTURES` names a folder with the model and `hi_*.wav` / `en_*.wav` clips.

## Models for notes and chat

Backend "Custom LLM", address `https://bifrost.thevm.space/v1`, with a Bifrost key named "muesli" that lists every MCP client with no tools. A client added to Bifrost later must be added to that key too, or its tools enter every request. The warnings and the order in the model list come from the model's prefix in `CustomLLMModelCatalog`.

A question asked during a recording gets the transcript so far, unless other meetings are selected. The running meeting is not searchable or cited until it is saved.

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
