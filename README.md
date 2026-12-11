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

## Project organisation

```
Root/
├─.gitignore
├─.secrets.json (not in repo)
├─README.md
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

```

## License

Licensed under the [Apache License, Version 2.0](./LICENSE).
