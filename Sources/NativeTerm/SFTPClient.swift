import Foundation

struct SFTPConnectionInfo {
    let profile: SessionProfile
    let password: String? // only in memory, never persisted
}

final class SFTPClient: @unchecked Sendable {
    enum ClientError: LocalizedError {
        case invalidProfile(String)
        case commandFailed(String)
        case connectionFailed(String)
        case cancelled
        case parseError(String)

        var errorDescription: String? {
            switch self {
            case .invalidProfile(let m): return m
            case .commandFailed(let m): return m
            case .connectionFailed(let m): return m
            case .cancelled: return "Cancelled."
            case .parseError(let m): return m
            }
        }
    }

    private let info: SFTPConnectionInfo
    private let controlPath: String
    private var activeProcesses: [Process] = []
    private let lock = NSLock()
    private var session: PersistentSFTPSession?
    private let sessionLock = NSLock()

    init(info: SFTPConnectionInfo) {
        self.info = info
        let safe = SessionProfile.sanitizeFileName(info.profile.name)
        self.controlPath = "/tmp/nativeterm-sftp-\(safe)-\(UUID().uuidString.prefix(8)).sock"
    }

    deinit {
        disconnect()
    }

    // MARK: - Public

    func connect(test: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let s = try self.startPersistentSession()
                    do {
                        // Verify session is responsive.
                        _ = try s.execute("pwd", timeout: 20)
                    } catch {
                        s.close()
                        throw error
                    }
                    self.sessionLock.lock()
                    let old = self.session
                    self.session = s
                    self.sessionLock.unlock()
                    old?.close()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func disconnect() {
        sessionLock.lock()
        let s = session
        session = nil
        sessionLock.unlock()
        s?.close()

        lock.lock()
        let procs = activeProcesses
        activeProcesses.removeAll()
        lock.unlock()
        for p in procs {
            if p.isRunning { p.terminate() }
        }
        // Ask master to exit (best-effort cleanup for any leftover control socket).
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        proc.arguments = ["-O", "exit", "-o", "ControlPath=\(controlPath)", targetHost()]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()
        try? FileManager.default.removeItem(atPath: controlPath)
    }

    private func activeSession() throws -> PersistentSFTPSession {
        sessionLock.lock()
        let s = session
        sessionLock.unlock()
        guard let s else {
            throw ClientError.connectionFailed("Not connected.")
        }
        return s
    }

    private func runSessionCommand(_ command: String, timeout: TimeInterval = 60, progress: (@Sendable (String) -> Void)? = nil) async throws -> PersistentSFTPSession.Result {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let s = try self.activeSession()
                    let r = try s.execute(command, timeout: timeout, progress: progress)
                    cont.resume(returning: r)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    struct ListingDiagnostics {
        var rawStdout: String = ""
        var rawStderr: String = ""
        var exitCode: Int32 = 0
        var parsedCount: Int = 0
        var rejected: [(line: String, reason: String)] = []
        var passedToUI: Int = 0
    }
    private(set) var lastListingDiagnostics: ListingDiagnostics?

    func remoteWorkingDirectory() async throws -> String {
        let result = try await runSessionCommand("pwd", timeout: 20)
        NSLog("[SFTP] pwd isError=%@ stdout=%@ stderr=%@", String(result.isError), result.stdout, result.stderr)
        if result.isError {
            let msg = formatSFTPErrorString(stdout: result.stdout, stderr: result.stderr, fallback: "pwd failed")
            throw ClientError.commandFailed(msg)
        }
        let out = result.stdout
        for line in out.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("remote working directory:") {
                let path = String(trimmed.dropFirst("remote working directory:".count)).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty { return path }
            }
        }
        // Fallback: last non-empty line that looks like a path.
        let lines = out.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("sftp>") }
        if let last = lines.last, last.hasPrefix("/") {
            return last
        }
        throw ClientError.parseError("Could not determine remote working directory. Output: \(out)")
    }

    func listDirectory(path: String) async throws -> [FileItem] {
        let remotePath = normalizeRemotePath(path)
        let command = "ls -la \(sftpQuote(remotePath))"
        let result = try await runSessionCommand(command, timeout: 60)

        NSLog("[SFTP] listDirectory path=%@ isError=%@", remotePath, String(result.isError))
        NSLog("[SFTP] raw stdout (%ld bytes):\n%@", result.stdout.utf8.count, result.stdout)
        if !result.stderr.isEmpty {
            NSLog("[SFTP] raw stderr:\n%@", result.stderr)
        }

        if result.isError {
            let msg = formatSFTPErrorString(stdout: result.stdout, stderr: result.stderr, fallback: "ls failed: \(remotePath)")
            throw ClientError.commandFailed(msg)
        }

        let parsed = parseLSOutput(result.stdout, directoryPath: remotePath)
        var diag = parsed.diagnostics
        diag.rawStdout = result.stdout
        diag.rawStderr = result.stderr
        diag.exitCode = result.isError ? 1 : 0
        diag.parsedCount = parsed.items.count
        diag.passedToUI = parsed.items.count
        lastListingDiagnostics = diag

        NSLog("[SFTP] parsed entries: %d", parsed.items.count)
        NSLog("[SFTP] rejected lines: %d", diag.rejected.count)
        for rej in diag.rejected {
            NSLog("[SFTP] REJECTED: %@ | reason: %@", rej.line, rej.reason)
        }
        NSLog("[SFTP] FileItems passed to UI: %d", parsed.items.count)

        return parsed.items
    }

    func makeDirectory(path: String) async throws {
        let r = try await runSessionCommand("mkdir \(sftpQuote(path))", timeout: 30)
        if r.isError { throw ClientError.commandFailed(formatSFTPErrorString(stdout: r.stdout, stderr: r.stderr, fallback: "mkdir failed: \(path)")) }
    }

    func removeFile(path: String) async throws {
        let target = normalizeRemotePathString(path)
        NSLog("[SFTP][DEL] rm file: %@", target)
        let r = try await runSessionCommand("rm \(sftpQuote(target))", timeout: 30)
        NSLog("[SFTP][DEL] rm result isError=%@ stdout=%@ stderr=%@", String(r.isError), r.stdout, r.stderr)
        if r.isError {
            let err = formatSFTPErrorString(stdout: r.stdout, stderr: r.stderr, fallback: "Failed to remove file: \(target)")
            throw ClientError.commandFailed("rm \(target): \(err)")
        }
    }

    private func formatSFTPError(_ r: CommandResult, fallback: String) -> String {
        let stderr = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let stdoutLines = r.stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("sftp>") }
        let stdout = stdoutLines.joined(separator: " | ")

        if !stderr.isEmpty && !stdout.isEmpty { return "\(stderr) | stdout: \(stdout)" }
        if !stderr.isEmpty { return stderr }
        if !stdout.isEmpty { return stdout }
        return "\(fallback) (exit \(r.exitCode), no output)"
    }

    func removeDirectory(path: String, protectedPaths: [String] = [], progress: (@Sendable (String) -> Void)? = nil) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.removeDirectorySync(path: path, protectedPaths: protectedPaths, progress: progress)
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func removeDirectorySync(path: String, protectedPaths: [String] = [], progress: (@Sendable (String) -> Void)? = nil) throws {
        let target = normalizeRemotePathString(path)
        NSLog("[SFTP][DEL] removeDirectory requested path=%@ normalized=%@", path, target)
        try validateRemoteDeletionPath(target, protectedPaths: protectedPaths)

        let started = Date()
        var filesDeleted = 0
        var dirsDeleted = 0
        progress?("[SFTP][DELETE] Starting recursive deletion: \(target)")

        let session = try activeSession()
        try removeDirectoryRecursive(path: target, root: target, session: session, progress: progress, filesDeleted: &filesDeleted, dirsDeleted: &dirsDeleted)

        let elapsed = String(format: "%.2f", Date().timeIntervalSince(started))
        progress?("[SFTP][DELETE] Completed: \(target)")
        progress?("[SFTP][DELETE] Summary: files deleted=\(filesDeleted), directories deleted=\(dirsDeleted), elapsed=\(elapsed)s")
    }

    private func removeDirectoryRecursive(path: String, root: String, session: PersistentSFTPSession, progress: (@Sendable (String) -> Void)?, filesDeleted: inout Int, dirsDeleted: inout Int) throws {
        let target = normalizeRemotePathString(path)
        NSLog("[SFTP][DEL] recurse enter target=%@ root=%@", target, root)
        try validateRemoteDeletionPath(target, protectedPaths: [])
        guard isPath(target, withinRoot: root) else {
            throw ClientError.commandFailed("Refusing to delete path outside selected directory: \(target)")
        }

        progress?("[SFTP][DELETE] Scanning directory: \(target)")
        let items = try listDirectoryViaSession(path: target, session: session)
        NSLog("[SFTP][DEL] listing for %@ returned %d entries", target, items.count)
        for item in items {
            NSLog("[SFTP][DEL] entry name=%@ path=%@ isDir=%@ isSymlink=%@ perms=%@",
                  item.name, item.path, String(item.isDirectory), String(item.isSymlink), item.permissions ?? "")
        }

        for item in items {
            if item.name == "." || item.name == ".." { continue }
            let childPath = normalizeRemotePathString(item.path)
            guard isPath(childPath, withinRoot: root) else {
                throw ClientError.commandFailed("Refusing to delete path outside selected directory: \(childPath)")
            }

            // Never follow symlinks; delete the symlink itself.
            if item.isDirectory && !item.isSymlink {
                NSLog("[SFTP][DEL] descending into directory: %@", childPath)
                try removeDirectoryRecursive(path: childPath, root: root, session: session, progress: progress, filesDeleted: &filesDeleted, dirsDeleted: &dirsDeleted)
            } else {
                let kind = item.isSymlink ? "symlink" : "file"
                progress?("[SFTP][DELETE] Deleting \(kind): \(childPath)")
                do {
                    try removeFileViaSession(path: childPath, session: session)
                    filesDeleted += 1
                    progress?("[SFTP][DELETE] Deleted \(kind): \(childPath)")
                } catch {
                    let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    progress?("[SFTP][DELETE] FAILED \(kind): \(childPath) | \(msg)")
                    throw error
                }
            }
        }

        // Directory is now empty (post-order): remove it.
        progress?("[SFTP][DELETE] Removing directory: \(target)")
        do {
            try rmdirViaSession(path: target, session: session)
            dirsDeleted += 1
            progress?("[SFTP][DELETE] Deleted directory: \(target)")
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            progress?("[SFTP][DELETE] FAILED directory: \(target) | \(msg)")
            throw error
        }
    }

    private func validateRemoteDeletionPath(_ path: String, protectedPaths: [String]) throws {
        let normalized = normalizeRemotePathString(path)
        if normalized == "/" {
            throw ClientError.invalidProfile("Refusing to delete remote filesystem root.")
        }
        if normalized == "." || normalized.isEmpty {
            throw ClientError.invalidProfile("Refusing to delete an unresolved/relative remote path.")
        }
        if !normalized.hasPrefix("/") {
            throw ClientError.invalidProfile("Refusing to delete non-absolute remote path: \(normalized)")
        }
        let parts = normalized.split(separator: "/").map(String.init)
        if parts.isEmpty {
            throw ClientError.invalidProfile("Refusing to delete remote filesystem root.")
        }
        // Protect common home roots as an extra safety net (exact match only).
        if parts.count == 2 && (parts[0] == "home" || parts[0] == "Users" || parts[0] == "var") {
            // /home, /Users, /var are not home dirs but dangerous; /home/user is 2 parts -> protect.
            // actually /home/user splits to ["home","user"] count 2 - that would block legitimate home dir deletion (which we also want).
        }
        // Block exact home-directory targets when they can be identified.
        for protected in protectedPaths {
            let p = normalizeRemotePathString(protected)
            if !p.isEmpty && normalized == p {
                throw ClientError.invalidProfile("Refusing to delete protected remote path: \(p)")
            }
        }
        // Heuristic: block top-level user home directories (/home/<user>, /Users/<user>, /root).
        if normalized == "/root" { throw ClientError.invalidProfile("Refusing to delete protected remote path: \(normalized)") }
        if parts.count == 2 && (parts[0] == "home" || parts[0] == "Users") {
            throw ClientError.invalidProfile("Refusing to delete remote home directory: \(normalized)")
        }
    }

    private func isPath(_ path: String, withinRoot root: String) -> Bool {
        let p = normalizeRemotePathString(path)
        let r = normalizeRemotePathString(root)
        if p == r { return true }
        let prefix = r.hasSuffix("/") ? r : r + "/"
        return p.hasPrefix(prefix)
    }

    private func isDirectoryNotEmptyError(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("directory not empty")
            || m.contains("not empty")
            || m.contains("directory is not empty")
            || m.contains("enotempty")
    }

    func rename(from: String, to: String) async throws {
        let r = try await runSessionCommand("rename \(sftpQuote(from)) \(sftpQuote(to))", timeout: 30)
        if r.isError { throw ClientError.commandFailed(formatSFTPErrorString(stdout: r.stdout, stderr: r.stderr, fallback: "rename failed: \(from)")) }
    }

    func chmod(path: String, mode: String) async throws {
        let r = try await runSessionCommand("chmod \(mode) \(sftpQuote(path))", timeout: 30)
        if r.isError { throw ClientError.commandFailed(formatSFTPErrorString(stdout: r.stdout, stderr: r.stderr, fallback: "chmod failed: \(path)")) }
    }

    func download(remotePath: String, localPath: String, isDirectory: Bool, progress: @escaping @Sendable (String) -> Void) async throws {
        let localDir = (localPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: localDir, withIntermediateDirectories: true)
        let flag = isDirectory ? "-r " : ""
        // Use lcd then get
        let r1 = try await runSessionCommand("lcd \(sftpQuote(localDir))", timeout: 30)
        if r1.isError {
            throw ClientError.commandFailed(formatSFTPErrorString(stdout: r1.stdout, stderr: r1.stderr, fallback: "lcd failed: \(localDir)"))
        }
        let r = try await runSessionCommand("get \(flag)\(sftpQuote(remotePath)) \(sftpQuote((localPath as NSString).lastPathComponent))", timeout: 3600, progress: progress)
        if r.isError { throw ClientError.commandFailed(formatSFTPErrorString(stdout: r.stdout, stderr: r.stderr, fallback: "download failed: \(remotePath)")) }
    }

    func upload(localPath: String, remotePath: String, isDirectory: Bool, progress: @escaping @Sendable (String) -> Void) async throws {
        let remoteDir = (remotePath as NSString).deletingLastPathComponent
        let flag = isDirectory ? "-r " : ""
        let r1 = try await runSessionCommand("cd \(sftpQuote(remoteDir))", timeout: 30)
        if r1.isError {
            throw ClientError.commandFailed(formatSFTPErrorString(stdout: r1.stdout, stderr: r1.stderr, fallback: "cd failed: \(remoteDir)"))
        }
        let r = try await runSessionCommand("put \(flag)\(sftpQuote(localPath)) \(sftpQuote((remotePath as NSString).lastPathComponent))", timeout: 3600, progress: progress)
        if r.isError { throw ClientError.commandFailed(formatSFTPErrorString(stdout: r.stdout, stderr: r.stderr, fallback: "upload failed: \(localPath)")) }
    }

    func stat(path: String) async throws -> FileItem? {
        let items = try await listDirectory(path: (path as NSString).deletingLastPathComponent)
        let name = (path as NSString).lastPathComponent
        return items.first(where: { $0.name == name })
    }

    // MARK: - Command execution

    struct CommandResult {
        let stdout: String
        let stderr: String
        let exitCode: Int32
    }

    private func formatSFTPErrorString(stdout: String, stderr: String, fallback: String) -> String {
        let err = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let stdoutLines = stdout
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("sftp>") }
        let out = stdoutLines.joined(separator: " | ")
        if !err.isEmpty && !out.isEmpty { return "\(err) | stdout: \(out)" }
        if !err.isEmpty { return err }
        if !out.isEmpty { return out }
        return fallback
    }

    private func listDirectoryViaSession(path: String, session: PersistentSFTPSession) throws -> [FileItem] {
        let remotePath = normalizeRemotePath(path)
        let command = "ls -la \(sftpQuote(remotePath))"
        let result = try session.execute(command, timeout: 60)
        NSLog("[SFTP][session] ls path=%@ isError=%@ stdoutBytes=%d stderr=%@", remotePath, String(result.isError), result.stdout.utf8.count, result.stderr)
        if result.isError {
            let msg = formatSFTPErrorString(stdout: result.stdout, stderr: result.stderr, fallback: "ls failed: \(remotePath)")
            throw ClientError.commandFailed(msg)
        }
        let parsed = parseLSOutput(result.stdout, directoryPath: remotePath)
        NSLog("[SFTP][session] ls parsed=%d rejected=%d path=%@", parsed.items.count, parsed.diagnostics.rejected.count, remotePath)
        for rej in parsed.diagnostics.rejected {
            NSLog("[SFTP][session] REJECTED: %@ | reason: %@", rej.line, rej.reason)
        }
        return parsed.items
    }

    private func removeFileViaSession(path: String, session: PersistentSFTPSession) throws {
        let target = normalizeRemotePathString(path)
        NSLog("[SFTP][DEL][session] rm file: %@", target)
        let r = try session.execute("rm \(sftpQuote(target))", timeout: 60)
        NSLog("[SFTP][DEL][session] rm result isError=%@ stdout=%@ stderr=%@", String(r.isError), r.stdout, r.stderr)
        if r.isError {
            let err = formatSFTPErrorString(stdout: r.stdout, stderr: r.stderr, fallback: "Failed to remove file: \(target)")
            throw ClientError.commandFailed("rm \(target): \(err)")
        }
    }

    private func rmdirViaSession(path: String, session: PersistentSFTPSession) throws {
        let target = normalizeRemotePathString(path)
        NSLog("[SFTP][DEL][session] rmdir: %@", target)
        let r = try session.execute("rmdir \(sftpQuote(target))", timeout: 60)
        NSLog("[SFTP][DEL][session] rmdir result isError=%@ stdout=%@ stderr=%@", String(r.isError), r.stdout, r.stderr)
        if r.isError {
            let err = formatSFTPErrorString(stdout: r.stdout, stderr: r.stderr, fallback: "Failed to remove directory: \(target)")
            throw ClientError.commandFailed("rmdir \(target): \(err)")
        }
    }

    private func startPersistentSession() throws -> PersistentSFTPSession {
        let profile = info.profile
        if profile.useSSHConfigAlias {
            if profile.sshAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ClientError.invalidProfile("SSH alias is required.")
            }
        } else {
            if profile.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ClientError.invalidProfile("Host is required.")
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")

        var args: [String] = []
        args += ["-o", "ControlMaster=auto"]
        args += ["-o", "ControlPath=\(controlPath)"]
        args += ["-o", "ControlPersist=600"]
        args += ["-o", "ConnectTimeout=15"]
        args += ["-o", "ConnectionAttempts=1"]
        if profile.compression { args.append("-C") }
        if profile.keepAlive {
            args += ["-o", "ServerAliveInterval=30"]
            args += ["-o", "ServerAliveCountMax=3"]
        }

        switch profile.authMethod {
        case .agent:
            args += ["-o", "PreferredAuthentications=publickey"]
            args += ["-o", "IdentitiesOnly=no"]
        case .privateKey:
            let key = NSString(string: profile.identityFile).expandingTildeInPath
            args += ["-i", key]
            args += ["-o", "IdentitiesOnly=yes"]
            args += ["-o", "PreferredAuthentications=publickey"]
            args += ["-o", "IdentityAgent=none"]
        case .password:
            args += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
            args += ["-o", "PubkeyAuthentication=no"]
            args += ["-o", "IdentitiesOnly=yes"]
        case .sshpass:
            args += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
            args += ["-o", "PubkeyAuthentication=no"]
            args += ["-o", "IdentitiesOnly=yes"]
        }

        if !profile.useSSHConfigAlias {
            args += ["-P", String(profile.port)]
        }

        // Interactive persistent session: no -b -
        args.append(targetHost())

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"

        var askpassScriptURL: URL?
        var askpassFileURL: URL?

        if profile.authMethod == .password, let password = info.password, !password.isEmpty {
            let script = try makeAskpassScript(password: password)
            askpassScriptURL = script.scriptURL
            askpassFileURL = script.passwordURL
            env["SSH_ASKPASS"] = script.scriptURL.path
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = env["DISPLAY"] ?? "nativeterm:0"
        } else if profile.authMethod == .sshpass {
            guard let password = info.password, !password.isEmpty else {
                throw ClientError.invalidProfile("Password is required for sshpass.")
            }
            guard isExecutableAvailable("sshpass") else {
                throw ClientError.connectionFailed("sshpass is not installed. Install it or use SSH agent/private key/password with Keychain.")
            }
            let pwURL = try writePasswordFile(password: password)
            askpassFileURL = pwURL
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            var wrapped = ["sshpass", "-f", pwURL.path, "/usr/bin/sftp"]
            wrapped.append(contentsOf: args)
            args = wrapped
        }

        process.arguments = args
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let cleanup = { [weak self] in
            self?.cleanupAskpass(scriptURL: askpassScriptURL, passwordURL: askpassFileURL)
        }

        register(process)
        do {
            try process.run()
        } catch {
            cleanup()
            unregister(process)
            throw ClientError.connectionFailed("Failed to start sftp session: \(error.localizedDescription)")
        }

        let session = PersistentSFTPSession(process: process, stdinPipe: stdinPipe, stdoutPipe: stdoutPipe, stderrPipe: stderrPipe, cleanup: { [weak self] in
            cleanup()
            self?.unregister(process)
        })
        session.drainStartup()
        NSLog("[SFTP] persistent session started")
        return session
    }

    func runSFTPBatchAsync(commands: [String], allowInteractiveAuth: Bool, progress: (@Sendable (String) -> Void)? = nil) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try self.runSFTPBatchSync(commands: commands, allowInteractiveAuth: allowInteractiveAuth, progress: progress)
                    cont.resume(returning: result)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    func runSFTPBatchSync(commands: [String], allowInteractiveAuth: Bool, progress: (@Sendable (String) -> Void)? = nil) throws -> CommandResult {
        let profile = info.profile
        if profile.useSSHConfigAlias {
            if profile.sshAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ClientError.invalidProfile("SSH alias is required.")
            }
        } else {
            if profile.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw ClientError.invalidProfile("Host is required.")
            }
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")

        var args: [String] = []
        // Connection/control options
        args += ["-o", "ControlMaster=auto"]
        args += ["-o", "ControlPath=\(controlPath)"]
        args += ["-o", "ControlPersist=600"]
        args += ["-o", "ConnectTimeout=15"]
        args += ["-o", "ConnectionAttempts=1"]
        // Do not auto-accept unknown host keys. Respect user's known_hosts/ssh config.
        if profile.compression { args.append("-C") }
        if profile.keepAlive {
            args += ["-o", "ServerAliveInterval=30"]
            args += ["-o", "ServerAliveCountMax=3"]
        }

        switch profile.authMethod {
        case .agent:
            args += ["-o", "BatchMode=yes"]
            args += ["-o", "PreferredAuthentications=publickey"]
            args += ["-o", "IdentitiesOnly=no"]
        case .privateKey:
            let key = NSString(string: profile.identityFile).expandingTildeInPath
            args += ["-i", key]
            args += ["-o", "IdentitiesOnly=yes"]
            args += ["-o", "PreferredAuthentications=publickey"]
            args += ["-o", "BatchMode=yes"]
            args += ["-o", "IdentityAgent=none"]
        case .password:
            // Use askpass helper
            args += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
            args += ["-o", "PubkeyAuthentication=no"]
            args += ["-o", "IdentitiesOnly=yes"]
        case .sshpass:
            // handled below via sshpass wrapper
            args += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
            args += ["-o", "PubkeyAuthentication=no"]
            args += ["-o", "IdentitiesOnly=yes"]
        }

        if !profile.useSSHConfigAlias {
            args += ["-P", String(profile.port)]
        }

        args += ["-b", "-"]
        args.append(targetHost())

        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"

        var askpassScriptURL: URL?
        var askpassFileURL: URL?

        if profile.authMethod == .password, let password = info.password, !password.isEmpty {
            // SSH_ASKPASS helper script
            let script = try makeAskpassScript(password: password)
            askpassScriptURL = script.scriptURL
            askpassFileURL = script.passwordURL
            env["SSH_ASKPASS"] = script.scriptURL.path
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = env["DISPLAY"] ?? "nativeterm:0"
        } else if profile.authMethod == .sshpass {
            // sshpass -f file
            guard let password = info.password, !password.isEmpty else {
                throw ClientError.invalidProfile("Password is required for sshpass.")
            }
            guard isExecutableAvailable("sshpass") else {
                throw ClientError.connectionFailed("sshpass is not installed. Install it or use SSH agent/private key/password with Keychain.")
            }
            let pwURL = try writePasswordFile(password: password)
            askpassFileURL = pwURL
            // Wrap: sshpass -f file sftp ...
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            var wrapped = ["sshpass", "-f", pwURL.path, "/usr/bin/sftp"]
            wrapped.append(contentsOf: args)
            args = wrapped
        }

        process.arguments = args
        process.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutCollector = DataCollector()
        let stderrCollector = DataCollector()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty {
                stdoutCollector.append(data)
                if let text = String(data: data, encoding: .utf8) {
                    progress?(text)
                }
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty {
                stderrCollector.append(data)
                if let text = String(data: data, encoding: .utf8) {
                    progress?(text)
                }
            }
        }

        register(process)
        defer { unregister(process) }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            cleanupAskpass(scriptURL: askpassScriptURL, passwordURL: askpassFileURL)
            throw ClientError.connectionFailed("Failed to start sftp: \(error.localizedDescription)")
        }

        // Write batch commands
        let batch = commands.joined(separator: "\n") + "\nquit\n"
        if let data = batch.data(using: .utf8) {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: data)
        }
        try? stdinPipe.fileHandleForWriting.close()

        process.waitUntilExit()
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        cleanupAskpass(scriptURL: askpassScriptURL, passwordURL: askpassFileURL)

        let out = String(data: stdoutCollector.data, encoding: .utf8) ?? ""
        let err = String(data: stderrCollector.data, encoding: .utf8) ?? ""

        if process.terminationStatus != 0 {
            let combined = err.isEmpty ? out : err
            // Common messages
            if combined.lowercased().contains("permission denied") ||
                combined.lowercased().contains("no such file") ||
                combined.lowercased().contains("connection closed") ||
                combined.lowercased().contains("not found") {
                // return as failure but with output
                return CommandResult(stdout: out, stderr: combined.trimmingCharacters(in: .whitespacesAndNewlines), exitCode: process.terminationStatus)
            }
        }

        return CommandResult(stdout: out, stderr: err.trimmingCharacters(in: .whitespacesAndNewlines), exitCode: process.terminationStatus)
    }

    private func targetHost() -> String {
        let p = info.profile
        if p.useSSHConfigAlias {
            return p.sshAlias
        }
        let user = p.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = p.host.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(user)@\(host)"
    }

    private func normalizeRemotePath(_ path: String) -> String {
        if path.isEmpty { return "." }
        return path
    }

    private func sftpQuote(_ path: String) -> String {
        // SFTP batch commands: wrap in double quotes and escape embedded double quotes/backslashes.
        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    // MARK: - Askpass / sshpass helpers

    private func makeAskpassScript(password: String) throws -> (scriptURL: URL, passwordURL: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nativeterm-askpass-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pwURL = dir.appendingPathComponent("pw")
        let scriptURL = dir.appendingPathComponent("askpass.sh")

        try Data(password.utf8).write(to: pwURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pwURL.path)

        let script = "#!/bin/sh\n/bin/cat \(shellSingleQuote(pwURL.path))\n"
        try Data(script.utf8).write(to: scriptURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        return (scriptURL, pwURL)
    }

    private func writePasswordFile(password: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nativeterm-sshpass-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pwURL = dir.appendingPathComponent("pw")
        try Data(password.utf8).write(to: pwURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: pwURL.path)
        return pwURL
    }

    private func cleanupAskpass(scriptURL: URL?, passwordURL: URL?) {
        if let scriptURL { try? FileManager.default.removeItem(at: scriptURL.deletingLastPathComponent()) }
        if let passwordURL { try? FileManager.default.removeItem(at: passwordURL.deletingLastPathComponent()) }
    }

    private func shellSingleQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private func isExecutableAvailable(_ name: String) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        proc.arguments = [name]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch { return false }
    }

    private func register(_ process: Process) {
        lock.lock(); activeProcesses.append(process); lock.unlock()
    }
    private func unregister(_ process: Process) {
        lock.lock(); activeProcesses.removeAll { $0 === process }; lock.unlock()
    }

    // MARK: - ls parsing

    private struct ParseResult {
        let items: [FileItem]
        var diagnostics: ListingDiagnostics
    }

    private func parseLSOutput(_ output: String, directoryPath: String) -> ParseResult {
        var items: [FileItem] = []
        var diag = ListingDiagnostics()
        let lines = output.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .newlines)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if trimmed.hasPrefix("total ") { continue }
            if trimmed.hasPrefix("sftp>") { continue }

            switch parseLSLine(trimmed, directoryPath: directoryPath) {
            case .success(let item):
                items.append(item)
            case .failure(let err):
                // Do not silently discard unrecognized lines.
                NSLog("[SFTP] Unparsed ls line: %@ | reason: %@", trimmed, err.reason)
                diag.rejected.append((line: trimmed, reason: err.reason))
            }
        }
        return ParseResult(items: items, diagnostics: diag)
    }

    private enum LineParseError: Error {
        case reason(String)
    }

    private struct ParseFailure: Error { let reason: String }

    private func parseLSLine(_ line: String, directoryPath: String) -> Result<FileItem, ParseFailure> {
        // Standard OpenSSH sftp ls -la formats (Linux/BSD/macOS/FreeBSD):
        // perms links owner group size month day time/year name
        // FreeBSD may show '?' for link count. Some systems omit group/owner.
        let parts = splitWhitespace(line, maxSplits: 8)
        guard parts.count >= 7 else {
            return .failure(ParseFailure(reason: "too few columns (\(parts.count)): expected ls -l style output"))
        }

        let perms = parts[0]
        guard let first = perms.first, "dl-cbps".contains(first) else {
            // Not a file entry (could be an error message from server/sftp).
            return .failure(ParseFailure(reason: "not a file entry (does not start with file type char)"))
        }

        // Try common 9-field format first: perms nlink owner group size month day time/year name
        if parts.count >= 9 {
            let name = extractName(from: parts, nameIndex: 8, isSymlink: first == "l")
            let size = Int64(parts[4]) ?? parseInt64Fallback(parts)
            let dateStr = parts[5] + " " + parts[6] + " " + parts[7]
            let modified = parseDate(dateStr)
            let item = makeFileItem(name: name, perms: perms, first: first, size: size, modified: modified, directoryPath: directoryPath)
            return .success(item)
        }

        // 8-field fallback (missing group or owner): perms nlink owner size month day time/year name
        if parts.count == 8 {
            let name = extractName(from: parts, nameIndex: 7, isSymlink: first == "l")
            let size = Int64(parts[3]) ?? Int64(parts[4]) ?? 0
            let dateStr = parts[4] + " " + parts[5] + " " + parts[6]
            let modified = parseDate(dateStr)
            let item = makeFileItem(name: name, perms: perms, first: first, size: size, modified: modified, directoryPath: directoryPath)
            return .success(item)
        }

        // 7-field minimal fallback (best effort)
        let name = parts.last ?? ""
        let size = parts.compactMap { Int64($0) }.last ?? 0
        let item = makeFileItem(name: extractNameRaw(name, isSymlink: first == "l"), perms: perms, first: first, size: size, modified: nil, directoryPath: directoryPath)
        return .success(item)
    }

    private func extractName(from parts: [String], nameIndex: Int, isSymlink: Bool) -> String {
        guard nameIndex < parts.count else { return parts.last ?? "" }
        let raw = parts[nameIndex...].joined(separator: " ")
        return extractNameRaw(raw, isSymlink: isSymlink)
    }

    private func extractNameRaw(_ raw: String, isSymlink: Bool) -> String {
        var name = raw
        if isSymlink, let arrow = name.range(of: " -> ") {
            name = String(name[..<arrow.lowerBound])
        }
        return decodeSFTPEscapes(name)
    }

    private func decodeSFTPEscapes(_ s: String) -> String {
        // sftp ls may emit octal escapes like \316\273 for UTF-8 bytes.
        var bytes: [UInt8] = []
        bytes.reserveCapacity(s.utf8.count)
        let utf8 = Array(s.utf8)
        var i = 0
        var changed = false
        while i < utf8.count {
            if utf8[i] == UInt8(ascii: "\\"),
               i + 3 < utf8.count,
               utf8[i+1] >= UInt8(ascii: "0"), utf8[i+1] <= UInt8(ascii: "7"),
               utf8[i+2] >= UInt8(ascii: "0"), utf8[i+2] <= UInt8(ascii: "7"),
               utf8[i+3] >= UInt8(ascii: "0"), utf8[i+3] <= UInt8(ascii: "7") {
                let a = Int(utf8[i+1] - UInt8(ascii: "0"))
                let b = Int(utf8[i+2] - UInt8(ascii: "0"))
                let c = Int(utf8[i+3] - UInt8(ascii: "0"))
                let val = a * 64 + b * 8 + c
                if val <= 255 {
                    bytes.append(UInt8(val))
                    i += 4
                    changed = true
                    continue
                }
            }
            bytes.append(utf8[i])
            i += 1
        }
        if !changed { return s }
        if let decoded = String(bytes: bytes, encoding: .utf8) { return decoded }
        return s
    }

    private func parseInt64Fallback(_ parts: [String]) -> Int64 {
        // Find the first numeric-looking field after perms/nlink/owner/group that is plausible as size.
        for p in parts.dropFirst(1) {
            if let v = Int64(p) { return v }
        }
        return 0
    }

    private func normalizeRemotePathString(_ path: String) -> String {
        guard !path.isEmpty else { return "." }
        // Preserve leading slash, collapse duplicate slashes, remove trailing slash (except root).
        let isAbsolute = path.hasPrefix("/")
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var cleaned: [String] = []
        for p in parts {
            if p == "." { continue }
            if p == ".." {
                if !cleaned.isEmpty && cleaned.last != ".." { cleaned.removeLast() }
                continue
            }
            cleaned.append(p)
        }
        let joined = cleaned.joined(separator: "/")
        if isAbsolute {
            return "/" + joined
        }
        return joined.isEmpty ? "." : joined
    }

    private func makeFileItem(name: String, perms: String, first: Character, size: Int64, modified: Date?, directoryPath: String) -> FileItem {
        let isDir = first == "d"
        let isSymlink = first == "l"

        // Some SFTP servers return absolute paths in ls output; handle that.
        let rawName = name
        let cleanName: String
        let fullPath: String
        if rawName.hasPrefix("/") {
            let lastComponent = (rawName as NSString).lastPathComponent
            if lastComponent == "." || lastComponent == ".." {
                // Preserve dot entries so callers can skip them; normalizing would collapse them.
                cleanName = lastComponent
                fullPath = normalizeRemotePathString(rawName)
            } else {
                fullPath = normalizeRemotePathString(rawName)
                cleanName = (fullPath as NSString).lastPathComponent
            }
        } else {
            cleanName = rawName
            if directoryPath == "." || directoryPath.isEmpty {
                fullPath = cleanName
            } else {
                let base = directoryPath.hasSuffix("/") ? String(directoryPath.dropLast()) : directoryPath
                fullPath = normalizeRemotePathString(base + "/" + cleanName)
            }
        }
        return FileItem(
            name: cleanName,
            path: fullPath,
            isDirectory: isDir,
            size: size,
            modified: modified,
            permissions: perms,
            isSymlink: isSymlink
        )
    }

    private func splitWhitespace(_ s: String, maxSplits: Int) -> [String] {
        var result: [String] = []
        var current = ""
        var splits = 0
        var inSpace = false
        for ch in s {
            if ch.isWhitespace {
                if !inSpace && !current.isEmpty {
                    if splits < maxSplits {
                        result.append(current)
                        current = ""
                        splits += 1
                        inSpace = true
                    } else {
                        current.append(ch)
                    }
                } else if splits >= maxSplits {
                    current.append(ch)
                }
                inSpace = true
            } else {
                if inSpace && splits < maxSplits {
                    inSpace = false
                }
                inSpace = false
                current.append(ch)
            }
        }
        if !current.isEmpty {
            result.append(current.trimmingCharacters(in: .whitespaces))
        }
        // if we over-split due to space handling, clean
        if result.count > maxSplits + 1 {
            let tail = result[maxSplits...].joined(separator: " ")
            result = Array(result[..<maxSplits]) + [tail]
        }
        return result
    }

    private func parseDate(_ s: String) -> Date? {
        let fmts = ["MMM d HH:mm", "MMM d yyyy", "MMM dd HH:mm", "MMM dd yyyy"]
        let locale = Locale(identifier: "en_US_POSIX")
        for fmt in fmts {
            let df = DateFormatter()
            df.locale = locale
            df.dateFormat = fmt
            if let d = df.date(from: s) {
                // if no year, assume current year
                if !fmt.contains("yyyy") {
                    var comps = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: d)
                    comps.year = Calendar.current.component(.year, from: Date())
                    return Calendar.current.date(from: comps)
                }
                return d
            }
        }
        return nil
    }
}

private final class PipeAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let sem = DispatchSemaphore(value: 0)
    private var onAppend: (@Sendable (Data) -> Void)?

    func setOnAppend(_ handler: (@Sendable (Data) -> Void)?) {
        lock.lock(); onAppend = handler; lock.unlock()
    }

    func append(_ data: Data) {
        lock.lock()
        buffer.append(data)
        let handler = onAppend
        lock.unlock()
        handler?(data)
        sem.signal()
    }

    func wait(until sentinel: Data, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            lock.lock()
            let found = buffer.range(of: sentinel) != nil
            lock.unlock()
            if found { return true }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return false }
            _ = sem.wait(timeout: .now() + min(remaining, 0.1))
        }
    }

    func consume(through sentinel: Data) -> Data {
        lock.lock()
        defer { lock.unlock() }
        if let range = buffer.range(of: sentinel) {
            let out = Data(buffer[..<range.lowerBound])
            buffer.removeSubrange(..<range.upperBound)
            return out
        }
        // Fallback: try matching sentinel without trailing newline (CRLF/LF differences)
        let sentinelStr = String(data: sentinel, encoding: .utf8) ?? ""
        let trimmed = sentinelStr.trimmingCharacters(in: .newlines)
        if !trimmed.isEmpty, let tokenData = trimmed.data(using: .utf8), let range = buffer.range(of: tokenData) {
            let out = Data(buffer[..<range.lowerBound])
            var end = range.upperBound
            // consume trailing CR/LF after token
            while end < buffer.endIndex {
                let b = buffer[end]
                if b == 10 || b == 13 { end = buffer.index(after: end) } else { break }
            }
            buffer.removeSubrange(..<end)
            return out
        }
        let out = buffer
        buffer.removeAll()
        return out
    }

    func drain() -> Data {
        lock.lock(); let d = buffer; buffer.removeAll(); lock.unlock(); return d
    }
}

private final class PersistentSFTPSession: @unchecked Sendable {
    struct Result {
        let stdout: String
        let stderr: String
        let isError: Bool
    }

    private let process: Process
    private let stdinHandle: FileHandle
    private let stdoutAcc = PipeAccumulator()
    private let stderrAcc = PipeAccumulator()
    private let lock = NSLock()
    private var closed = false
    private var commandCounter = 0
    private let cleanup: () -> Void

    init(process: Process, stdinPipe: Pipe, stdoutPipe: Pipe, stderrPipe: Pipe, cleanup: @escaping () -> Void) {
        self.process = process
        self.stdinHandle = stdinPipe.fileHandleForWriting
        self.cleanup = cleanup

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak stdoutAcc] h in
            let d = h.availableData
            if !d.isEmpty { stdoutAcc?.append(d) }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak stderrAcc] h in
            let d = h.availableData
            if !d.isEmpty { stderrAcc?.append(d) }
        }
    }

    func drainStartup(timeout: TimeInterval = 10) {
        // Wait briefly for initial banner/prompt to arrive, then discard.
        let sentinel = Data("__NT_STARTUP__\n".utf8)
        let errSentinel = Data("__NT_STARTUP_ERR__\n".utf8)
        let line = "!echo __NT_STARTUP_ERR__ 1>&2\n!echo __NT_STARTUP__\n"
        guard let data = line.data(using: .utf8) else { return }
        try? stdinHandle.write(contentsOf: data)
        _ = stdoutAcc.wait(until: sentinel, timeout: timeout)
        _ = stderrAcc.wait(until: errSentinel, timeout: timeout)
        _ = stdoutAcc.consume(through: sentinel)
        _ = stderrAcc.consume(through: errSentinel)
    }

    func execute(_ command: String, timeout: TimeInterval = 60, progress: (@Sendable (String) -> Void)? = nil) throws -> Result {
        lock.lock()
        defer {
            stdoutAcc.setOnAppend(nil)
            stderrAcc.setOnAppend(nil)
            lock.unlock()
        }
        if closed { throw SFTPClient.ClientError.connectionFailed("SFTP session is closed.") }
        guard process.isRunning else {
            throw SFTPClient.ClientError.connectionFailed("SFTP session is not running.")
        }
        commandCounter += 1
        let id = commandCounter
        let outSentinel = "__NT_OUT_\(id)__"
        let errSentinel = "__NT_ERR_\(id)__"
        let line = "\(command)\n!echo \(errSentinel) 1>&2\n!echo \(outSentinel)\n"
        guard let data = line.data(using: .utf8) else {
            throw SFTPClient.ClientError.commandFailed("Could not encode SFTP command.")
        }
        if let progress {
            stdoutAcc.setOnAppend { d in if let s = String(data: d, encoding: .utf8), !s.isEmpty { progress(s) } }
            stderrAcc.setOnAppend { d in if let s = String(data: d, encoding: .utf8), !s.isEmpty { progress(s) } }
        }
        try stdinHandle.write(contentsOf: data)

        let outOk = stdoutAcc.wait(until: Data((outSentinel + "\n").utf8), timeout: timeout)
        let errOk = stderrAcc.wait(until: Data((errSentinel + "\n").utf8), timeout: timeout)

        let outData = stdoutAcc.consume(through: Data((outSentinel + "\n").utf8))
        let errData = stderrAcc.consume(through: Data((errSentinel + "\n").utf8))

        var stdout = String(data: outData, encoding: .utf8) ?? String(decoding: outData, as: UTF8.self)
        var stderr = String(data: errData, encoding: .utf8) ?? String(decoding: errData, as: UTF8.self)
        stdout = cleanSFTPOutput(stdout)
        stderr = cleanSFTPErrOutput(stderr)

        if !outOk || !errOk {
            let code = process.isRunning ? nil : process.terminationStatus
            let detail = code.map { " (process exited \($0))" } ?? ""
            throw SFTPClient.ClientError.commandFailed("SFTP session timed out waiting for response\(detail). command=\(command) stderr=\(stderr) stdout=\(stdout)")
        }
        if !process.isRunning {
            let code = process.terminationStatus
            throw SFTPClient.ClientError.connectionFailed("SFTP session exited unexpectedly (status \(code)). \(stderr)")
        }

        let isError = !stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Result(stdout: stdout, stderr: stderr, isError: isError)
    }

    func close() {
        lock.lock()
        guard !closed else { lock.unlock(); return }
        closed = true
        lock.unlock()
        try? stdinHandle.write(contentsOf: Data("bye\n".utf8))
        try? stdinHandle.close()
        if process.isRunning {
            // Give it a moment to exit cleanly.
            let deadline = Date().addingTimeInterval(2)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning { process.terminate() }
        }
        cleanup()
    }

    private func cleanSFTPOutput(_ s: String) -> String {
        s.components(separatedBy: .newlines)
            .filter { line in
                let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.hasPrefix("sftp>") { return false }
                if t.contains("__NT_OUT_") || t.contains("__NT_ERR_") || t.contains("__NT_STARTUP__") { return false }
                return true
            }
            .joined(separator: "\n")
    }

    private func cleanSFTPErrOutput(_ s: String) -> String {
        s.components(separatedBy: .newlines)
            .filter { line in
                let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { return false }
                if t.hasPrefix("Connected to ") { return false }
                if t.contains("__NT_ERR_") || t.contains("__NT_STARTUP_ERR__") { return false }
                return true
            }
            .joined(separator: "\n")
    }
}

final class DataCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var _data = Data()

    func append(_ data: Data) {
        lock.lock(); _data.append(data); lock.unlock()
    }

    var data: Data {
        lock.lock(); let d = _data; lock.unlock(); return d
    }
}
