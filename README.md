# Capture

Capture is a lightweight native macOS menu-bar screenshot utility inspired by the Windows Snipping Tool.

**Beta:** `0.1.0`  
**Platform:** Apple silicon macOS 13 or newer  
**License:** MIT

Press `⌘⇧S`, drag across an area, and Capture copies the selected image to the clipboard. Captures can also be saved manually or automatically when auto-save is enabled in Preferences.

## Features

- Native AppKit menu-bar app with no Dock icon
- Global `⌘⇧S` shortcut with automatic fallbacks
- Frozen-display selection overlay with live dimensions
- Native-resolution PNG/TIFF clipboard capture
- Optional PNG auto-save; disabled by default
- Recent captures stored only during the current app session
- System or in-app notification for every capture
- Preview window with Copy, Save As, and Reveal in Finder actions
- Preference and permission status panel
- Annotation tools: pen, highlighter, arrow, rectangle, ellipse, text, blur/redaction
- Eyedropper color picker with a live color swatch
- Undo and clear controls
- Background preview styles: original, white, black, gradient
- Small ad-hoc-signed binary with no third-party runtime dependencies

## Requirements

- Apple silicon Mac
- macOS 13 or newer
- Screen Recording permission for captures
- Notification permission is optional
- Swift toolchain and macOS SDK

Xcode Command Line Tools or Xcode are recommended:

```sh
xcode-select --install
```

## Local setup

Clone the project:

```sh
git clone https://github.com/saggypatel/Capture.git
cd Capture
```

If you have working Xcode developer tools, build normally:

```sh
make build
```

On a machine with an SDK and Swift toolchain but no working `xcrun`, the build script can use an explicit toolchain:

```sh
export SWIFTC="/path/to/swiftc"
export SDK="/path/to/MacOSX.sdk"
export ZIG="/path/to/zig"   # enables the Zig fallback linker
make build
```

The build script also auto-detects a bundled standalone toolchain in `${TMPDIR}/opencode/toolchain`.

The app is created at:

```text
build/Capture.app
```

Launch it:

```sh
open build/Capture.app
```

To install it in `/Applications`:

```sh
make install
```

## First launch

Capture is a menu-bar agent and does not add a Dock icon.

On first launch it opens Preferences. Grant these permissions only if you want to use the related feature:

- **Screen Recording:** required to capture display contents. Enable Capture under System Settings → Privacy & Security → Screen Recording.
- **Notifications:** optional. If denied, Capture uses a clickable in-app banner instead.

After rebuilding, macOS can treat an ad-hoc-signed app as a new app and require permission again.

## Shortcut

The preferred global shortcut is:

```text
⌘⇧S
```

Capture also checks built-in symbolic hotkeys and attempts exclusive registration. If `⌘⇧S` is unavailable, it tries:

1. `⌥⌘S`
2. `⌃⇧S`
3. `⌃⌥S`

The active shortcut is shown in Preferences and the menu-bar tooltip.

## Saving behavior

- Auto-save is **off by default**.
- When enabled, PNG files are saved to `~/Pictures/Capture` unless another folder is selected.
- Every capture is copied to the clipboard immediately.
- Use **Save As…** from the preview or notification when auto-save is off.
- Recent captures are kept in memory only and disappear when the app quits.

## Troubleshooting

### Capture permission is enabled but the screenshot is gray

Do not rebuild the app after granting permission if the app already has access. Quit Capture, remove old **Capture** entries from System Settings → Privacy & Security → Screen Recording, and re-add the exact app bundle you plan to use.

Then:

1. Launch `build/Capture.app` or `/Applications/Capture.app`.
2. Complete one capture attempt.
3. Quit and reopen Capture if macOS asks.
4. Verify Preferences shows **Screen Recording: Granted**.

### Permission prompt repeats after rebuilding

The beta release is ad-hoc signed. Every rebuild changes its code identity. A Developer ID signing certificate is required for a stable identity across releases.

### No preview notification appears

Allow Notifications in Preferences and System Settings. If notifications are unavailable or denied, Capture uses an in-app clickable banner instead.

For capture diagnostics:

```sh
CAPTURE_DEBUG=1 open build/Capture.app
```

## Build commands

```sh
make build                 # build build/Capture.app
make icons                 # regenerate app and menu-bar icons
make clean                 # remove build/ artifacts
make install               # build and copy to /Applications/Capture.app
./scripts/generate-icons.sh
```

## Project structure

```text
Capture/
├── Sources/
│   ├── main.swift
│   ├── AppDelegate.swift
│   ├── HotKey.swift
│   ├── Overlay.swift
│   ├── ScreenCapture.swift
│   ├── Models.swift
│   ├── Notifications.swift
│   ├── FallbackNotifier.swift
│   ├── PreviewWindow.swift
│   └── PreferencesWindow.swift
├── Resources/
│   ├── Info.plist
│   ├── AppIcon.icns
│   └── MenuBarIcon*.png
├── scripts/
│   ├── build.sh
│   ├── generate-icons.sh
│   ├── GenerateIcons.swift
│   └── toolchain.sh
├── Makefile
└── README.md
```

## Editing captures

Open a capture from a notification or Recent Captures to enter the preview and annotation editor.

- Choose Pen or Highlight, then drag over the image.
- Add arrows, rectangles, ellipses, text, or a blur/redaction area.
- Use Color to choose a swatch, or the eyedropper tool to sample pixels from the capture.
- Undo individual annotations or clear all annotations.
- Choose Original, White, Black, or Gradient as a preview/background style.
- Copy Again and Save As… export the annotated result. Reveal in Finder opens the most recently saved file.

## Beta status

This is beta `0.1.0`. Annotation and background tools are new and may need tuning across Retina resolutions and different display scales. The app may also have issues with Screen Recording permission identity because it is ad-hoc signed for local builds. Test permission, notifications, Retina scaling, and multi-display capture on a machine before distributing builds.
