# Talkative

A voice interface to LLMs
by Truter Dojo Limited
Copyright 2026

This repository is listed on [truter.world](https://truter.world).

## Platforms

This app runs on 
- iOS (iPhone and iPad)
- macOS (as a native Mac app)
- tvOS
- visionOS (as a native Vision Pro app)
- watchOS

Purpose: test SST/TTS AI

## Interface

Segmented control: Select voice provider: ElevenLABs ┆ xAI
Segmented control: Select LLM provider: Claude ┆ Siri ┆ xAI (Siri only where the device supports it)
Drop-down list: Select TTS voice
Drop-down list: Select STT language
Range control: Select speaker speed

Information labels:
- Mic source, e.g. built-in, AirPods, remote control (tvOS)
- Speaker output, e.g. built-in, AirPods, HomePods, etc

Animated graphs:
- Mic input

Scrolling conversation

## MCP tools

- Average noise level (specify number of seconds to average over, max: 3600 or length of conversation of less than 3600)
- Average signal to noise level (specify number of seconds to average over, max: 3600 or length of conversation of less than 3600)
- Select a different provider (specify voice or LLM, specify new provider)
- Select a different voice
- List available voices
- Select a different voice speed

These tools are available only to the LLM providers inside the app. The app does not listen for outside MCP clients: it opens no port and has no MCP transport, by design.

## API keys

These keys are short-lived and the application will need to be updated frequently to receive new hard-coded API keys
See (file)[./.secrets.json] with general shape:-

```json
{
    "ApiKeys": {
        "ElevenLabs": "sk_...",
        "xAI": "xai-...",
        "Anthropic": "sk-ant-..."
    }
}
```

This file is not in the repository. Create it yourself and add your own API keys in.

While Listen is on, the app waits for you to speak and pause, transcribes what you said in the selected STT language, and sends it to the LLM. The voice provider does the transcribing: ElevenLabs (Scribe) or xAI. The app stops taking in speech while it is waiting for the LLM, so one thing is answered at a time.

A conversation can run without touching the screen: turn Listen on once, then speak, pause, and hear the reply. To cut a reply short, talk over it; the reply stops and what you said is sent once you pause. This relies on the system's echo cancellation, which removes the app's own voice from the microphone input so that it does not answer itself. Where echo cancellation cannot be turned on, the app instead stops taking in speech until the reply has finished, and a reply cannot be interrupted by voice.

Replies are spoken by the selected voice provider, ElevenLabs or xAI, in the voice selected in the controls. Each provider's voice list is fetched with its key: ElevenLabs lists the voices of the account the key belongs to, xAI its built-in voices. The providers only produce a limited range of speeds themselves (ElevenLabs 0.7 to 1.2, xAI 0.7 to 1.5); the rest of the 0.5 to 2.0 range is made up by playing the audio faster or slower.

Siri needs no key: it uses Apple's on-device language model through the FoundationModels framework, which requires Apple Intelligence and version 26 or later of the system software. Apple has no on-device model on Apple TV or Apple Watch, so Siri is not offered there, nor on devices that cannot run Apple Intelligence.

Each build copies the file into the app as `Secrets.json`, so rebuild after changing a key. Without the file the app still builds, and says in the conversation that a key is missing. Anyone with a copy of a built app can read the keys out of it, so do not distribute builds.

## Signing

Simulator builds need no setup. To run on a real device you need to supply your own Apple development team, and it must stay out of the repository.

1. Create a file named `.local.xcconfig` in the repository root, next to `Signing.xcconfig`:

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   BUNDLE_ID_PREFIX = com.example
   ```

   - `DEVELOPMENT_TEAM` is your 10-character Team ID, shown under Membership details at [developer.apple.com/account](https://developer.apple.com/account).
   - `BUNDLE_ID_PREFIX` is a reverse-domain prefix of your own. Bundle identifiers are registered to one team, so the default prefix will not sign under yours.

2. Reopen the project in Xcode. Every target now signs automatically with your team.

`.local.xcconfig` is ignored by git (the `.*` rule in `.gitignore`), so it cannot be committed by accident. `Signing.xcconfig`, which is committed, includes it when it exists.

**Do not choose a team in Xcode's Signing & Capabilities tab, and do not edit the bundle identifier there.** Xcode saves those choices into `talkative.xcodeproj/project.pbxproj`, which is committed. If the tab shows "None" for the team after step 1, the file is misnamed or in the wrong folder.

Before you commit or open a pull request, check that nothing personal has slipped into the project file:

```sh
git grep -n -E "DEVELOPMENT_TEAM|DevelopmentTeam" -- talkative.xcodeproj
```

This should print nothing. If it prints a line, remove it with:

```sh
sed -i '' -E '/DEVELOPMENT_TEAM = |DevelopmentTeam = /d' talkative.xcodeproj/project.pbxproj
```

## Testing

Unit tests use [Swift Testing](https://developer.apple.com/documentation/testing) and live in `Tests/`. They run against the Mac app: press ⌘U with the Mac scheme selected, or run

```sh
xcodebuild test -project talkative.xcodeproj -scheme Mac -destination "platform=macOS"
```

## Project organisation

```
Root/
├─.gitignore
├─.secrets.json (not in repo)
├─.local.xcconfig (not in repo)
├─LICENSE
├─README.md
├─Signing.xcconfig
├─talkative.xcodeproj/
├─Graphics/
┆ ├─AppIcon.iconset/
├─Shared/
┆ ├─AppKit/
┆ ├─SwiftUI/
┆ ├─UIKit/
├─Targets/
┆ ├─iPad/
┆ ├─iPhone/
┆ ├─TV/
┆ ├─Mac/
┆ ├─VisionPro/
┆ ├─Watch/
├─Tests/

```

## License

Licensed under the [Apache License, Version 2.0](./LICENSE).
