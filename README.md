# NativeTerm

A small native macOS (Apple Silicon) terminal app built with Swift + AppKit and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## Features

- Native macOS window/tabbing (lightweight AppKit, no Electron)
- Unicode support via SwiftTerm + CoreText font fallback
- Multiple tabs (one shell session per tab)
- Customizable font and colors (live apply, persisted)
- Keybindings:
  - `⌘T` — New Tab
  - `⌘W` — Close Tab
  - `⌘←` — Previous Tab
  - `⌘→` — Next Tab
  - `⌘N` — New Window
  - `⌘,` — Settings
  - `⌘K` — Clear buffer

## Build & Run

Requires Xcode command line tools (Swift 6+) on macOS 13+.

```bash
# Run directly (dev)
swift run

# Or build a release binary
swift build -c release
# Binary at: .build/release/NativeTerm
```

To package as a `.app` bundle:

```bash
./scripts/package_app.sh
open build/NativeTerm.app
```

## Configuration

- Config/data directory: `~/.config/NativeTerm/`
- Terminal options: `~/.config/NativeTerm/options.conf`
- SSH/SFTP profiles: `~/.config/NativeTerm/sessions/*.conf`
- On first launch after upgrade, existing data from legacy `~/.config/mterminal/` is migrated automatically (missing files copied; existing files in the new location are never overwritten). The legacy directory is kept as a backup.

## Notes

- The app launches your login shell (`$SHELL`, fallback `/bin/zsh`).
- For best results, run as a normal macOS app bundle (the packaging script does this).
- Terminal emulation is provided by SwiftTerm; this app focuses on the native shell, tabs, and preferences.
