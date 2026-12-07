import Foundation

struct SessionProfile: Identifiable, Equatable {
    var id: String { fileName }
    var fileName: String // sanitized base filename without extension
    var name: String
    var host: String
    var port: Int
    var username: String
    var authMethod: AuthMethod
    var identityFile: String
    var passwordStorage: PasswordStorage
    var initialDirectory: String
    var compression: Bool
    var keepAlive: Bool
    var useSSHConfigAlias: Bool
    var sshAlias: String
    var useCustomCommand: Bool
    var customCommand: String
    var antiIdleEnabled: Bool
    var antiIdleIntervalSeconds: Int
    var antiIdleString: String

    enum AuthMethod: String, CaseIterable {
        case agent
        case privateKey = "private_key"
        case password
        case sshpass

        var label: String {
            switch self {
            case .agent: return "SSH Agent"
            case .privateKey: return "Private Key"
            case .password: return "Password"
            case .sshpass: return "sshpass (optional)"
            }
        }
    }

    enum PasswordStorage: String, CaseIterable {
        case keychain
        case prompt

        var label: String {
            switch self {
            case .keychain: return "Keychain"
            case .prompt: return "Prompt each time"
            }
        }
    }

    static func makeNew() -> SessionProfile {
        SessionProfile(
            fileName: "new-connection",
            name: "New Connection",
            host: "",
            port: 22,
            username: NSUserName(),
            authMethod: .agent,
            identityFile: "~/.ssh/id_ed25519",
            passwordStorage: .keychain,
            initialDirectory: "~",
            compression: false,
            keepAlive: true,
            useSSHConfigAlias: false,
            sshAlias: "",
            useCustomCommand: false,
            customCommand: "",
            antiIdleEnabled: false,
            antiIdleIntervalSeconds: 180,
            antiIdleString: " "
        )
    }

    func sanitizedFileName() -> String {
        Self.sanitizeFileName(name.isEmpty ? "connection" : name)
    }

    static func sanitizeFileName(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var result = ""
        var lastDash = false
        for scalar in name.lowercased().unicodeScalars {
            if allowed.contains(scalar) {
                result.unicodeScalars.append(scalar)
                lastDash = false
            } else if !lastDash {
                result.append("-")
                lastDash = true
            }
        }
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if result.isEmpty { result = "connection" }
        // prevent path traversal / hidden weirdness
        if result == "." || result == ".." { result = "connection" }
        return String(result.prefix(80))
    }

    static func encodeAntiIdleString(_ value: String) -> String {
        var out = ""
        for ch in value {
            switch ch {
            case "\\": out += "\\\\"
            case " ": out += "\\s"
            case "\t": out += "\\t"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            default: out.append(ch)
            }
        }
        return out
    }

    static func decodeAntiIdleString(_ value: String) -> String {
        var out = ""
        var it = value.makeIterator()
        while let ch = it.next() {
            guard ch == "\\" else {
                out.append(ch)
                continue
            }
            guard let next = it.next() else {
                out.append("\\")
                break
            }
            switch next {
            case "s": out.append(" ")
            case "t": out.append("\t")
            case "n": out.append("\n")
            case "r": out.append("\r")
            case "\\": out.append("\\")
            default:
                // Unknown escape: keep literally for forward-compat/manual edits.
                out.append("\\")
                out.append(next)
            }
        }
        return out
    }

    func validate() -> [String] {
        var errors: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("Name is required.")
        }
        if useCustomCommand {
            if customCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("Custom SSH command is required when custom command is enabled.")
            }
        } else if useSSHConfigAlias {
            if sshAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("SSH alias is required.")
            }
        } else {
            if host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("Host is required.")
            }
            if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append("Username is required.")
            }
            if port < 1 || port > 65535 {
                errors.append("Port must be between 1 and 65535.")
            }
        }
        if authMethod == .privateKey && identityFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("Identity file is required for private key auth.")
        }
        if antiIdleEnabled {
            if antiIdleIntervalSeconds < 1 {
                errors.append("Anti-idle interval must be at least 1 second.")
            }
            if antiIdleString.isEmpty {
                errors.append("Anti-idle character(s) cannot be empty when anti-idle is enabled.")
            }
        }
        return errors
    }

    func toINI() -> String {
        var lines: [String] = []
        lines.append("# NativeTerm connection profile")
        lines.append("")
        lines.append("[connection]")
        lines.append("name = \(name)")
        lines.append("host = \(host)")
        lines.append("port = \(port)")
        lines.append("username = \(username)")
        lines.append("use_ssh_alias = \(useSSHConfigAlias)")
        lines.append("ssh_alias = \(sshAlias)")
        lines.append("")
        lines.append("[authentication]")
        lines.append("method = \(authMethod.rawValue)")
        lines.append("identity_file = \(identityFile)")
        lines.append("password_storage = \(passwordStorage.rawValue)")
        lines.append("")
        lines.append("[remote]")
        lines.append("initial_directory = \(initialDirectory)")
        lines.append("")
        lines.append("[options]")
        lines.append("compression = \(compression)")
        lines.append("keep_alive = \(keepAlive)")
        lines.append("")
        lines.append("[ssh]")
        lines.append("use_custom_command = \(useCustomCommand)")
        lines.append("custom_command = \(customCommand)")
        lines.append("")
        lines.append("[anti_idle]")
        lines.append("enabled = \(antiIdleEnabled)")
        lines.append("interval_seconds = \(antiIdleIntervalSeconds)")
        lines.append("send = \(Self.encodeAntiIdleString(antiIdleString))")
        lines.append("")
        return lines.joined(separator: "\n")
    }

    static func fromINI(_ text: String, fileName: String) -> SessionProfile? {
        let values = INIParser.parse(text)
        let name = values["connection.name"] ?? fileName
        let host = values["connection.host"] ?? ""
        let port = Int(values["connection.port"] ?? "22") ?? 22
        let username = values["connection.username"] ?? NSUserName()
        let useAlias = INIParser.parseBool(values["connection.use_ssh_alias"] ?? "false")
        let sshAlias = values["connection.ssh_alias"] ?? ""
        let method = AuthMethod(rawValue: values["authentication.method"] ?? "agent") ?? .agent
        let identityFile = values["authentication.identity_file"] ?? "~/.ssh/id_ed25519"
        let passwordStorage = PasswordStorage(rawValue: values["authentication.password_storage"] ?? "keychain") ?? .keychain
        let initialDirectory = values["remote.initial_directory"] ?? "~"
        let compression = INIParser.parseBool(values["options.compression"] ?? "false")
        let keepAlive = INIParser.parseBool(values["options.keep_alive"] ?? "true")
        let useCustomCommand = INIParser.parseBool(values["ssh.use_custom_command"] ?? "false")
        let customCommand = values["ssh.custom_command"] ?? ""
        let antiIdleEnabled = INIParser.parseBool(values["anti_idle.enabled"] ?? "false")
        let antiIdleIntervalSeconds = max(1, Int(values["anti_idle.interval_seconds"] ?? "180") ?? 180)
        let antiIdleString = decodeAntiIdleString(values["anti_idle.send"] ?? "\\s")

        return SessionProfile(
            fileName: fileName,
            name: name,
            host: host,
            port: port,
            username: username,
            authMethod: method,
            identityFile: identityFile,
            passwordStorage: passwordStorage,
            initialDirectory: initialDirectory,
            compression: compression,
            keepAlive: keepAlive,
            useSSHConfigAlias: useAlias,
            sshAlias: sshAlias,
            useCustomCommand: useCustomCommand,
            customCommand: customCommand,
            antiIdleEnabled: antiIdleEnabled,
            antiIdleIntervalSeconds: antiIdleIntervalSeconds,
            antiIdleString: antiIdleString
        )
    }
}

enum INIParser {
    static func parse(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        var section = ""
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            if section.isEmpty {
                result[key] = value
            } else {
                result["\(section).\(key)"] = value
            }
        }
        return result
    }

    static func parseBool(_ value: String) -> Bool {
        switch value.lowercased() {
        case "1", "true", "yes", "on": return true
        default: return false
        }
    }
}
