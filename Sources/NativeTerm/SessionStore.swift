import Foundation

final class SessionStore {
    static let shared = SessionStore()

    let directoryURL: URL

    init(directoryURL: URL? = nil) {
        if let directoryURL {
            self.directoryURL = directoryURL
        } else {
            self.directoryURL = AppPaths.sessionsDirectory
        }
    }

    func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    func loadProfiles() -> [SessionProfile] {
        do {
            try ensureDirectory()
        } catch {
            return []
        }
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil)) ?? []
        var profiles: [SessionProfile] = []
        for file in files where file.pathExtension.lowercased() == "conf" {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let base = file.deletingPathExtension().lastPathComponent
            guard let profile = SessionProfile.fromINI(text, fileName: base) else { continue }
            profiles.append(profile)
        }
        return profiles.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func save(_ profile: SessionProfile) throws -> SessionProfile {
        try ensureDirectory()
        var final = profile
        var base = SessionProfile.sanitizeFileName(final.name)
        if base.isEmpty { base = "connection" }

        // Ensure unique filename (except when updating same file).
        var candidate = base
        var counter = 2
        while fileExists(for: candidate) && candidate != final.fileName {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        final.fileName = candidate

        let url = fileURL(for: final.fileName)
        let data = Data(final.toINI().utf8)
        let tmp = url.appendingPathExtension("tmp")
        try data.write(to: tmp, options: .atomic)
        // .atomic already writes safely; ensure final location
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: tmp, to: url)
        return final
    }

    func delete(_ profile: SessionProfile) throws {
        let url = fileURL(for: profile.fileName)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    func rename(_ profile: SessionProfile, newName: String) throws -> SessionProfile {
        var updated = profile
        let oldFileName = profile.fileName
        updated.name = newName
        let saved = try save(updated)
        if oldFileName != saved.fileName {
            let oldURL = fileURL(for: oldFileName)
            if FileManager.default.fileExists(atPath: oldURL.path) {
                try? FileManager.default.removeItem(at: oldURL)
            }
        }
        return saved
    }

    func duplicate(_ profile: SessionProfile) throws -> SessionProfile {
        var copy = profile
        copy.name = profile.name + " Copy"
        copy.fileName = "" // force new filename
        return try save(copy)
    }

    func fileExists(for baseName: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: baseName).path)
    }

    func fileURL(for baseName: String) -> URL {
        let safe = SessionProfile.sanitizeFileName(baseName)
        return directoryURL.appendingPathComponent(safe).appendingPathExtension("conf")
    }
}
