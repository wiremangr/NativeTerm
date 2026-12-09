# NativeTerm

A small native macOS (Apple Silicon) terminal app built with Swift + AppKit and [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm).

## Features

- Native macOS window/tabbing (lightweight AppKit, no Electron)
- Unicode support via SwiftTerm + CoreText font fallback
- Multiple tabs (one shell session per tab)
- Customizable font and colors (live apply, persisted)
- SFTP drag & drop upload from macOS Finder/Desktop to the remote server
- With multiple tabs open, when there is a change in an unfocused tab the title changes to Bold for easy view
- Save Session: Export the current terminal session and available scrollback to a text file
- Session Logging: Start and stop logging terminal activity to a text file at any time
- Keybindings:
  - `⌘T` — New Tab
  - `⌘W` — Close Tab
  - `⌘←` — Previous Tab
  - `⌘→` — Next Tab
  - `⌘N` — New Window
  - `⌘,` — Settings
  - `⌘K` — Clear buffer
  - `⌘O` — Connection Manager
  - `⌘F` — Find in scrollback (Previous, Next, From Beginning)
  - `⌘ + ⇧ + Mouse Drag` - Column (rectangular) selection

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


## Notes

- The app launches your login shell (`$SHELL`, fallback `/bin/zsh`).
- For best results, run as a normal macOS app bundle (the packaging script does this).
- Terminal emulation is provided by SwiftTerm; this app focuses on the native shell, tabs, and preferences.

## Screenshots
### Main Terminal
<img width="1012" height="704" alt="image" src="https://github.com/user-attachments/assets/7a8a27ed-570b-4081-b401-ca3da0139a9b" />

### Connection Manager
<img width="812" height="564" alt="image" src="https://github.com/user-attachments/assets/f037e193-024a-4759-90ef-59ef44d8a46d" />

### Connection Profiles Management
<img width="1012" height="792" alt="image" src="https://github.com/user-attachments/assets/c3fb2acd-3ba4-4bd1-96d7-a2713f2a9b03" />

### SFTP Session
<img width="1292" height="844" alt="image" src="https://github.com/user-attachments/assets/701cfdca-240b-430b-a4ad-d3ffa611dda2" />



