# Talkative

A voice interface to LLMs
by Truter Dojo Limited
Copyright 2026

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
Segmented control: Select LLM provider: Claude ┆ Siri ┆ xAI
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

Replies are spoken with the ElevenLabs voice selected in the controls, whose list is fetched from the account the key belongs to. xAI voices are not connected yet, so replies are silent while xAI is the voice provider.

Replies are streamed. The text appears as the LLM writes it, and each sentence is sent to ElevenLabs as soon as it is complete and played while its audio is still arriving, so the first words are heard before the reply is finished. Whatever the LLM says before calling a tool is spoken too. Speech arrives as uncompressed 24 kHz audio, the highest rate every ElevenLabs plan includes. On Apple Watch, speaker speeds outside the range ElevenLabs produces itself (0.7 to 1.2) are played at the nearest speed in that range.

Siri needs no key: it uses Apple's on-device language model through the FoundationModels framework, which requires Apple Intelligence and version 26 or later of the system software. Apple has no on-device model on Apple TV or Apple Watch, so Siri is unavailable there.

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
