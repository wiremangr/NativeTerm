import Foundation

enum AppPaths {
    static let appConfigFolderName = "NativeTerm"
    static let legacyConfigFolderName = "mterminal"

    static var configRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
    }

    static var baseDirectory: URL {
        configRoot.appendingPathComponent(appConfigFolderName, isDirectory: true)
    }

    static var legacyBaseDirectory: URL {
        configRoot.appendingPathComponent(legacyConfigFolderName, isDirectory: true)
    }

    static var sessionsDirectory: URL {
        baseDirectory.appendingPathComponent("sessions", isDirectory: true)
    }

    static var optionsFileURL: URL {
        baseDirectory.appendingPathComponent("options.conf")
    }

    /// Safe, idempotent migration from ~/.config/mterminal -> ~/.config/NativeTerm.
    /// - If old exists and new does not: copy old to new (old kept as backup).
    /// - If both exist: merge by copying only missing items from old into new.
    /// - Existing files in new are never overwritten. Conflicting old files remain in the old backup.
    /// - Always ensures new directory exists.
    static func migrateIfNeeded(fileManager: FileManager = .default) {
        let old = legacyBaseDirectory
        let new = baseDirectory
        let oldExists = fileManager.fileExists(atPath: old.path)
        let newExists = fileManager.fileExists(atPath: new.path)

        do {
            if oldExists && !newExists {
                // Copy entire legacy directory to preserve all data; keep old as backup.
                try fileManager.createDirectory(at: configRoot, withIntermediateDirectories: true)
                try fileManager.copyItem(at: old, to: new)
            } else if oldExists && newExists {
                // Merge safely: copy only items missing from new. Never overwrite existing files.
                try mergeMissingItems(from: old, to: new, fileManager: fileManager)
            }

            // Ensure new directory exists for fresh installs / after migration attempts.
            try fileManager.createDirectory(at: new, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
        } catch {
            // Do not discard data or crash silently; log for diagnostics.
            NSLog("[NativeTerm] Config migration/path setup failed: %@", error.localizedDescription)
            // Best-effort ensure new directories exist so app can still operate.
            try? fileManager.createDirectory(at: new, withIntermediateDirectories: true)
            try? fileManager.createDirectory(at: sessionsDirectory, withIntermediateDirectories: true)
        }
    }

    private static func mergeMissingItems(from oldDir: URL, to newDir: URL, fileManager: FileManager) throws {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        let items = try fileManager.contentsOfDirectory(at: oldDir, includingPropertiesForKeys: keys, options: [])
        for oldItem in items {
            let name = oldItem.lastPathComponent
            let newItem = newDir.appendingPathComponent(name)
            let newExists = fileManager.fileExists(atPath: newItem.path)
            let values = try? oldItem.resourceValues(forKeys: Set(keys))
            let isDir = values?.isDirectory == true
            let isSymlink = values?.isSymbolicLink == true

            if !newExists {
                try fileManager.copyItem(at: oldItem, to: newItem)
                continue
            }

            // Conflict: do not overwrite existing files. Never discard old (it remains in backup).
            // For directories (non-symlink), merge their contents recursively.
            if isDir && !isSymlink {
                var isNewDir: ObjCBool = false
                if fileManager.fileExists(atPath: newItem.path, isDirectory: &isNewDir), isNewDir.boolValue {
                    try mergeMissingItems(from: oldItem, to: newItem, fileManager: fileManager)
                }
                // If new exists but is not a directory, keep new and leave old in backup.
            }
            // For conflicting files/symlinks, keep existing new file; old remains in backup.
        }
    }
}
