# listen-later

An iPhone and iPad app that reads saved articles aloud, with the voice running on the device. Working title.

## Set up

Needs a Mac with Apple silicon, Xcode 27 and `brew install xcodegen`.

```sh
./tools/setup.sh
open ListenLab.xcodeproj
```

The script downloads the voice model and three test articles, then creates the Xcode project. Run it
again, or `xcodegen generate`, after changing `project.yml` or adding files.

## What's here

- `App/`: ListenLab, the app
- `ShareExtension/`: the share sheet card, which hands links over through `Shared/Inbox.swift`
- `Widgets/`: Home Screen and Lock Screen widgets, which read what the app writes through `Shelf/`
- `ListenKit/`: text, voice, clean-up, loudness and word timing, plus the `listen-render` command. Test with `swift test`
- `docs/PLAN.md`: the plan and what's left. `docs/RESEARCH.md`: the evidence behind it

The voice is [Phonon](https://github.com/gradium-ai/xn-ptts) by Gradium.
