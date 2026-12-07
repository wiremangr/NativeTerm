import Foundation

struct SSHHostAlias: Identifiable, Equatable {
    var id: String { name }
    let name: String
    let hostName: String?
    let user: String?
    let port: Int?
    let identityFile: String?
}

enum SSHConfig {
    static func loadAliases(path: String = "~/.ssh/config") -> [SSHHostAlias] {
        let expanded = NSString(string: path).expandingTildeInPath
        guard let text = try? String(contentsOfFile: expanded, encoding: .utf8) else { return [] }
        return parseAliases(text)
    }

    static func parseAliases(_ text: String) -> [SSHHostAlias] {
        var aliases: [SSHHostAlias] = []
        var currentNames: [String] = []
        var hostName: String?
        var user: String?
        var port: Int?
        var identityFile: String?

        func flush() {
            for name in currentNames {
                // Skip wildcards
                if name.contains("*") || name.contains("?") { continue }
                aliases.append(SSHHostAlias(name: name, hostName: hostName, user: user, port: port, identityFile: identityFile))
            }
            currentNames = []
            hostName = nil
            user = nil
            port = nil
            identityFile = nil
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = splitKeyValue(line)
            guard let key = parts.key, let value = parts.value else { continue }
            let lower = key.lowercased()
            if lower == "host" {
                flush()
                currentNames = value.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            } else if lower == "hostname" {
                if hostName == nil { hostName = value }
            } else if lower == "user" {
                if user == nil { user = value }
            } else if lower == "port" {
                if port == nil { port = Int(value) }
            } else if lower == "identityfile" {
                if identityFile == nil { identityFile = value }
            }
        }
        flush()
        return aliases
    }

    private static func splitKeyValue(_ line: String) -> (key: String?, value: String?) {
        // Supports "Key Value" and "Key=Value"
        if let eq = line.firstIndex(of: "=") {
            let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            return (key, value)
        }
        let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        guard parts.count == 2 else { return (nil, nil) }
        return (String(parts[0]), String(parts[1]).trimmingCharacters(in: .whitespaces))
    }
}
