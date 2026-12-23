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
- Mic input, or the reply while one is being spoken

Stop speaking button, shown beside the graph while a reply is being spoken

Scrolling conversation

## MCP tools

Tools that act on the app:

- Average noise level (specify number of seconds to average over, max: 3600 or length of conversation of less than 3600)
- Average signal to noise level (specify number of seconds to average over, max: 3600 or length of conversation of less than 3600)
- Select a different provider (specify voice or LLM, specify new provider)
- Select a different voice
- List available voices
- Select a different voice speed

Tools that look outside the app:

- Current date and time, from the device's clock, in the device's time zone or a named one
- The device's location, to about a kilometre and with the town and country where known. The system asks for permission the first time; the assistant is told to ask for the location only when a question needs it
- Current weather and a three-day outlook, from [Open-Meteo](https://open-meteo.com), for where the device is, a named place, or coordinates, in the units of the device's region
- A short feed of news headlines from Google News, in the device's language and region: the top stories, or stories on a topic, each with its publisher and age

The assistant has no other way of knowing the date, the place, the weather or the news, and is told so. When a tool cannot answer, because location is turned off, say, or a service is down, the tool reports the failure and the assistant is told to say it could not find out rather than guess. Tools never return estimates or remembered values.

These tools are available only to the LLM providers inside the app. The app does not listen for outside MCP clients: it opens no port and has no MCP transport, by design.

## API keys

The app needs a key for each service it talks to: ElevenLabs or xAI for speech, and Anthropic or xAI for replies. Enter them in the app, under **API keys** in the controls. Paste a key and choose Save; the row then reads "Saved". To replace a key, paste the new one over it. To remove one, choose the bin beside it.

Keys are kept in your iCloud Keychain, so a key is entered once: saving one on any device makes it available to all six apps on every device signed in to the same Apple Account. Replacing or removing a key likewise reaches them all. A key that arrives from another device shows as "Saved" the next time the app comes to the front. Keys are never shown again after saving and are not part of the built app, so a build can be shared without sharing keys. Keys are short-lived: when a provider rejects one, the conversation says so and a new key can be entered without rebuilding.

This needs iCloud Keychain turned on (Settings, your name, iCloud, Passwords & Keychain) on each device, and builds signed with the same development team (see Signing): the apps share the keys through a Keychain access group that belongs to the team. Keys saved by an earlier version, which kept them on the one device, are moved to iCloud Keychain the first time the app reads them.

A Mac build that is not signed with a development team cannot use iCloud Keychain. It keeps its keys on that Mac only, and macOS asks for permission to read them again after each rebuild. Sign the build (see Signing) to avoid both.

The Mac app runs under the Hardened Runtime, which lets it use the microphone and the user's location only because its entitlements (in `Targets/Mac`) say so. Without them macOS would refuse both silently, even with Talkative switched on under Privacy & Security, and the app would report that microphone access is turned off.

While Listen is on, the app waits for you to speak and pause, transcribes what you said in the selected STT language, and sends it to the LLM. The voice provider does the transcribing: ElevenLabs (Scribe) or xAI. The app stops taking in speech while it is waiting for the LLM, so one thing is answered at a time.

A conversation can run without touching the screen: turn Listen on once, then speak, pause, and hear the reply. To cut a reply short, talk over it: the reply pauses as soon as you seem to be speaking, and once you pause, what you said is transcribed and sent, and the reply stops for good. If what the microphone caught turns out not to be speech, a cough or a door, or is an echo of the reply itself, the reply carries on from where it paused and nothing is sent. This relies on the system's echo cancellation, which removes most of the app's own voice from the microphone input so that it does not answer itself. Where echo cancellation cannot be turned on, the app instead stops taking in speech until the reply has finished, and a reply cannot be interrupted by voice.

A message in the conversation can be copied: touch and hold it (on the Mac, secondary-click it) and choose Copy.

Replies are spoken by the selected voice provider, ElevenLabs or xAI, in the voice selected in the controls. Each provider's voice list is fetched with its key: ElevenLabs lists the voices of the account the key belongs to, xAI its built-in voices. The providers only produce a limited range of speeds themselves (ElevenLabs 0.7 to 1.2, xAI 0.7 to 1.5); the rest of the 0.5 to 2.0 range is made up by playing the audio faster or slower.

Replies are streamed. The text appears as the LLM writes it, and each sentence is sent to the voice provider as soon as it is complete, so the first words are heard before the reply is finished. Whatever the LLM says before calling a tool is spoken too. ElevenLabs speech arrives as uncompressed 24 kHz audio (the highest rate every ElevenLabs plan includes) and is played while it is still arriving; xAI sends each sentence whole. On Apple Watch the audio cannot be played faster or slower, so speeds outside the range the provider produces itself are played at the nearest speed in that range.

Siri needs no key: it uses Apple's on-device language model through the FoundationModels framework, which requires Apple Intelligence and version 26 or later of the system software. Apple has no on-device model on Apple TV or Apple Watch, so Siri is not offered there, nor on devices that cannot run Apple Intelligence.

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
