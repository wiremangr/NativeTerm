# Changelog

All notable changes to NativeTerm are documented in this file.

## [1.0.2] - 2026-12-10

### Fixed
- **Crash during high terminal output (e.g. `htop`)**: replaced the crash-prone bytes-output callback hook with a weak protocol-based output observer using an owned `[UInt8]` payload. This removes the stored Swift-closure callback path that caused infinite recursion/stack overflow on the SwiftTerm IO reader thread. Save Session and Log Session behavior is unchanged.

## [1.0.1] - 2026-12-09

### Added
- **Save Session**: export the current terminal session to a user-selected plain-text (`.txt`) file from the File menu or terminal context menu. The export includes the full available scrollback buffer and visible screen content and saves clean plain text (ANSI/control sequences removed).
- **Log Session**: record terminal output and echoed user input to a user-selected plain-text (`.txt`) file. A single dynamic menu item in the File menu and terminal context menu toggles between "Start Log Session…" and "Stop Log Session". Logging is per terminal tab/session, records echoed output only (no duplicate sent-input logging), strips ANSI/control sequences, and closes the log file cleanly when stopped or when the session closes.

### Changed
- **SwiftTerm dependency/build consistency**: pinned SwiftTerm to revision `2b534ab8baa1b692f53e820cfebf05f1acaa5085` and aligned SPM and `scripts/package_app.sh` manual fallback builds to the same local `.deps/SwiftTerm` source.

### Fixed
- **Local terminal startup directory**: new local terminal windows/tabs now start in the user's home directory (`$HOME`) instead of the filesystem root. SSH session startup behavior is unchanged.

## [1.0.0] - 2026-12-08

### Added
- **Open SFTP for this SSH session**: from an active SSH-profile terminal tab, open the SFTP client preselected for the same profile and auto-connect (terminal context menu and File menu).
- **Clone SSH session**: from an active SSH-profile terminal tab, open a new SSH tab to the same profile/host (fresh connection; terminal context menu and File menu).
- **SSH Anti-Idle (per profile)**: optional per-SSH-profile keep-active setting (disabled by default). Configurable interval (seconds) and send string (default: space). Anti-idle text is sent as actual PTY input to the active SSH session (not SSH protocol keepalive). Each SSH session runs its own independent timer using its profile settings; the timer stops on session disconnect/tab close.
- **Unread terminal tab indicator**: inactive local/SSH terminal tabs turn the tab title bold when new PTY output is received. The indicator clears when the tab becomes active/selected. Active-tab output does not trigger it. Anti-idle-generated input/echo output is suppressed from triggering the indicator.
- **Real-time SFTP delete progress**: recursive remote deletion reports progress in the Messages panel while running (start, scanning directory, deleting/removing items, per-item success, final summary, and exact failing path/error on failure).

### Changed
- **SFTP uses a persistent session per connection**: normal SFTP operations (connect/pwd/list/mkdir/rename/chmod/upload/download/delete) run over a single persistent interactive OpenSSH `sftp` session for the lifetime of the connection, instead of launching a new `sftp -b -` process per command. This avoids repeated authentication and control-master reuse issues.
- **SFTP recursive deletion**: runs over the active persistent SFTP session (no per-file/per-directory `sftp` process spawning) while preserving SFTP-only post-order traversal, path/symlink safety checks, and exact SFTP error reporting.
- **SFTP Messages log**: cleared at the start of each new connection attempt so the panel shows messages for the current session only.

### Fixed
- **SFTP password-auth connections**: fixed failures after connect (e.g. `Could not resolve remote working directory (pwd): Permission denied (publickey,password)`) caused by per-command `sftp` processes that did not carry password/ASKPASS state. Password-auth sessions now authenticate once in the persistent SFTP session.
- **SFTP delete feedback**: delete requests log immediately and surface the underlying SFTP error/exit details when an operation fails.
