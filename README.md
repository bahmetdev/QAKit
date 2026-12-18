# QAKit

Reusable `#if DEBUG`-only iOS QA notes sheet, floating markup/screenshot bar, and `qa-beta` build/feedback scripts.

## Targets

- **`QAKitCore`**: Headless models and controllers (`QAKitNotes`, `QAKitFeedbackStore`, `QAKitRecord`, `QAKitRecordStore`, `QAKitScreenCapture`, `QAKitHighlightFinder`, `QAKitFloatingHost`, `QAKitPassthroughWindow`, `QAKitMarkupSession`, `QAKitCanvasView`). No app-specific dependencies or bundled resources.
- **`QAKitUI`**: Ready-to-use SwiftUI + UIKit QA overlay (`QAKitSession`, `QAKitConfiguration`, `QAKitFloatingBarView`, `QAKitNotesSheetView`, `QAKitPictureViewer`). Voice recording is optional via `QAKitVoiceRecorder` + `QAKitAudioHooks`, so host apps without microphone/speech permissions omit mic controls automatically.

## Release Safety

Every Swift file under `Sources/` is wrapped in `#if DEBUG ... #endif` from line 1, with zero bundled `resources:`. Release builds compile empty object files with zero QA strings or symbols.

## Scripts (`scripts/`)

- `qa_prepare_notes.py`: Generates monotonic `QA-<N>.json` from open `qa-beta` PRs with `--url-scheme` and `--route-rules`.
- `qa_pull_feedback.sh`: Copies `Documents/qa-feedback` from a paired iPhone via `xcrun devicectl`.
- `stamp_debug_qa.sh`: Debug-only Xcode shell helper to embed QA notes JSON and clean non-Debug bundles.

## Agent Plugin

This repository also ships an [Agent Plugins 1.1.0](https://agent-plugins.org) manifest (`plugin.json`) bundling `skills/qakit-integrate/SKILL.md` so any compatible coding agent can integrate `QAKit` and verify Release isolation.
