---
name: qakit-integrate
description: Integrate QAKit (#if DEBUG-only iOS QA notes sheet, floating markup/screenshot overlay, PR notes generator, and device feedback pull scripts) into an iOS/SwiftUI/UIKit app cleanly and verify zero Release binary leaks.
---

# QAKit Integration Guide

Add `QAKit` (`QAKitCore` + `QAKitUI`) and its companion scripts to any iOS 18+ app while keeping Release and App Store builds completely free of QA UI, notes, and symbols.

## 1. Add Swift Package Dependency

- **SwiftPM URL:** `https://github.com/bahmetdev/QAKit` (or local package reference)
- **Minimum deployment target:** iOS 18.0
- **Products:**
  - `QAKitUI` (drop-in SwiftUI + UIKit floating bar, notes sheet, and picture viewer; re-exports/depends on `QAKitCore`)
  - `QAKitCore` (headless models, feedback store, screen capture, canvas, highlight finder, and passthrough window for custom host UIs)

## 2. Wire `#if DEBUG` Session Startup

Gate every `import QAKitCore` / `import QAKitUI` and all QAKit calls strictly inside `#if DEBUG ... #endif`:

```swift
#if DEBUG
import QAKitCore
import QAKitUI
import UIKit

@MainActor
final class AppQAController {
    private var session: QAKitSession?

    func attach(in scene: UIWindowScene, presenter: @escaping @MainActor () -> UIViewController?) {
        let config = QAKitConfiguration(
            notesResourceName: "AppQANotes",
            seenDefaultsKey: "app.qa.seenNumber",
            positionDefaultsKey: "app.qa.barPosition",
            defaultsPrefix: "app.qa.markup",
            appearance: QAKitAppearance(accent: .accentColor),
            onOpenLink: { url in
                // Handle deep link route inside your app and return true
                false
            },
            bottomBars: { rootView in [] },
            keyboardAccessoryBars: { rootView in [] },
            voiceRecorder: nil,
            audioHooks: .none,
            onHaptic: nil
        )
        session = QAKitSession.start(in: scene, presenter: presenter, config: config)
        session?.presentSheetIfNeeded()
    }
}
#endif
```

- **Optional voice feedback:** When `voiceRecorder` is `nil`, mic and transcription controls are automatically omitted, so host apps without microphone/speech permissions need zero extra `Info.plist` usage descriptions.
- **Custom deep-link highlights:** Add `.accessibilityIdentifier("...")` to views targeted by `QA-Highlight:` so `QAKitHighlightFinder` circles them automatically after `onOpenLink` opens the screen.

## 3. Bundle QA Notes in Debug Only (`scripts/stamp_debug_qa.sh`)

Add an Xcode **Run Script** build phase before code signing (keep "Based on dependency analysis" unchecked so `CONFIGURATION` switches always run it):

```sh
QA_NOTES_FILE="${APP_QA_NOTES_FILE:-}" \
QA_NOTES_RESOURCE_NAME="AppQANotes.json" \
  "$SRCROOT/../QAKit/scripts/stamp_debug_qa.sh"
```

*(If `QAKit` is resolved remotely via SPM, locate it in `$BUILD_DIR/../../SourcePackages/checkouts/QAKit/scripts/stamp_debug_qa.sh` or copy/call from your build script.)*

- On `Debug` builds with a valid JSON file at `QA_NOTES_FILE`, it copies `<resource>.json` into the app bundle.
- On `Release` or any non-`Debug` build, it deletes any stale `<resource>.json` from `${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}` and exits `0`.

## 4. Generate Notes from PRs & Pull Device Feedback

### Generate monotonic `QA-<N>.json` (`scripts/qa_prepare_notes.py`)

```sh
python3 /path/to/QAKit/scripts/qa_prepare_notes.py \
  --prs-json /tmp/open-qa-prs.json \
  --notes-dir "$HOME/qa-notes/<app-slug>" \
  --url-scheme "<app-scheme>" \
  --route-rules ./scripts/qa_route_rules.json
```

- **Use a dedicated `--notes-dir` per app** (for example `~/qa-notes/<app-slug>`) so `QA-<N>` numbering and `.last-qa-heads.json` stay isolated between apps.
- Optional PR body directives: `QA-Title:`, `QA-Check:`, `QA-Link: <app-scheme>://...`, `QA-Highlight: <accessibilityIdentifier>`.
- Pass `--dry-run` to preview the generated JSON without writing files.

### Pull feedback before reinstalling (`scripts/qa_pull_feedback.sh`)

```sh
/path/to/QAKit/scripts/qa_pull_feedback.sh \
  --bundle-id "<bundle-identifier>" \
  --out "$HOME/qa-notes/<app-slug>/feedback" \
  --best-effort
```

- Copies `Documents/qa-feedback` (records, marked/clean screenshots, feedback JSON, and optional `.m4a` notes) from the connected iPhone via `xcrun devicectl` before a new install overwrites or upgrades the container.

## 5. Mandatory Release Safety Verification

Before shipping any PR that integrates or updates QAKit, verify Release isolation on a real Release build:

1. **Bundle check:** Confirm `AppQANotes.json` is **absent** inside the built Release `.app` bundle.
2. **Binary marker scan:** Confirm `strings` on the Release app executable prints zero matches for `QAKit`, `qa-feedback`, `QANotes`, or your custom `QA_NOTES_RESOURCE_NAME`:
   ```sh
   strings "<Release.app>/<Executable>" | grep -iE "QAKit|qa-feedback|QANotes"
   ```
   *(Expected: no output / exit code 1.)*
