# Readio

An iPhone and iPad app that reads saved articles aloud, with the voice running on the device.

## Set up

Needs a Mac with Apple silicon, Xcode 27 and `brew install xcodegen`.

```sh
./tools/setup.sh
open Readio.xcodeproj
```

The script downloads the voice model and three test articles, then creates the Xcode project. Run it
again, or `xcodegen generate`, after changing `project.yml` or adding files.

## Test and build

`./tools/test.sh` runs every test on your Mac in a few seconds, and fails if any one takes longer than 3 seconds.
Tests don't run on GitHub. A push to `main` that changes more than docs or tests makes an unsigned archive there,
to prove the app still builds from a clean copy.

## What's here

- `App/`: Readio, the app
- `ShareExtension/`: the share sheet card, which hands links over through `Shared/Inbox.swift`
- `App/Sources/Assistant*.swift`: lets AI assistants add articles and feeds through an inbox on the server in `docs/MCP.md`
- `Widgets/`: Home Screen and Lock Screen widgets, which read what the app writes through `Shelf/`
- `ListenKit/`: text, voice, clean-up, loudness and word timing, plus the `listen-render` command
- `docs/PLAN.md`: the plan and what's left. `docs/RESEARCH.md`: the evidence behind it

The voice is [Phonon](https://github.com/gradium-ai/xn-ptts) by Gradium.
