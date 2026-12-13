import Darwin
import Foundation

/// A child spawned as the leader of its own process group, with piped stdio.
/// `Foundation.Process` can't set the process group, and the group is what lets one signal
/// take down the CLI together with every tool subprocess it started.
struct ChildProcess: Sendable {
    let pid: pid_t
    let stdin: FileHandle
    let stdout: FileHandle
    let stderr: FileHandle

    struct SpawnError: Error, CustomStringConvertible {
        let executable: String
        let code: Int32
        var description: String { "could not launch \(executable): \(String(cString: strerror(code)))" }
    }

    static func spawn(executable: String, arguments: [String], environment: [String: String],
                      directory: URL) throws -> ChildProcess {
        let input = try makePipe(), output = try makePipe(), errors = try makePipe()

        var actions = posix_spawn_file_actions_t(nil as OpaquePointer?)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input.read, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, output.write, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, errors.write, STDERR_FILENO)
        posix_spawn_file_actions_addchdir(&actions, directory.path)

        var attributes = posix_spawnattr_t(nil as OpaquePointer?)
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // CLOEXEC_DEFAULT: the child inherits only the three dup2'd descriptors.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        close(input.read)
        close(output.write)
        close(errors.write)
        guard code == 0 else {
            [input.write, output.read, errors.read].forEach { close($0) }
            throw SpawnError(executable: executable, code: code)
        }
        // Writing to a child that died must fail with EPIPE, not kill the app with SIGPIPE.
        _ = fcntl(input.write, F_SETNOSIGPIPE, 1)
        return ChildProcess(
            pid: pid,
            stdin: FileHandle(fileDescriptor: input.write, closeOnDealloc: true),
            stdout: FileHandle(fileDescriptor: output.read, closeOnDealloc: true),
            stderr: FileHandle(fileDescriptor: errors.read, closeOnDealloc: true))
    }

    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw SpawnError(executable: "pipe", code: errno) }
        fds.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        return (fds[0], fds[1])
    }

    func signalGroup(_ signal: Int32) {
        kill(-pid, signal)
    }

    /// Exit status from waitpid; call once stdout has closed, so the wait is brief.
    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                continuation.resume(returning: status)
            }
        }
    }

    /// Calls `body` with each newline-terminated line of stdout. Splits on 0x0A only: JSON text may
    /// legally contain U+2028, which `AsyncLineSequence` would treat as a line break.
    func forEachLine(_ body: (String) -> Void) async {
        var line: [UInt8] = []
        for await chunk in Self.chunks(of: stdout) {
            var rest = chunk[...]
            while let newline = rest.firstIndex(of: 0x0A) {
                line.append(contentsOf: rest[..<newline])
                body(String(decoding: line, as: UTF8.self))
                line.removeAll(keepingCapacity: true)
                rest = rest[(newline + 1)...]
            }
            line.append(contentsOf: rest)
        }
        if !line.isEmpty { body(String(decoding: line, as: UTF8.self)) }
    }

    /// The last `limit` bytes of stderr, read until the child closes it.
    func stderrTail(limit: Int = 8192) async -> String {
        var tail: [UInt8] = []
        for await chunk in Self.chunks(of: stderr) {
            tail.append(contentsOf: chunk)
            if tail.count > limit * 2 { tail.removeFirst(tail.count - limit) }
        }
        return String(decoding: tail.suffix(limit), as: UTF8.self)
    }

    /// Blocking reads on a dedicated thread: each chunk arrives as soon as the child writes it.
    private static func chunks(of handle: FileHandle) -> AsyncStream<[UInt8]> {
        AsyncStream { continuation in
            Thread {
                let fd = handle.fileDescriptor
                var buffer = [UInt8](repeating: 0, count: 65536)
                while true {
                    let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                    if n > 0 {
                        continuation.yield(Array(buffer[..<n]))
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                continuation.finish()
            }.start()
        }
    }
}

/// The user's login-shell environment, read once. A GUI app launched from Finder gets a bare
/// PATH, so CLIs installed by Homebrew, npm or the Claude installer aren't found without this.
enum LoginEnvironment {
    static let variables: [String: String] = load()

    static func which(_ name: String) -> String? {
        let path = variables["PATH"] ?? ""
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = path.split(separator: ":").map(String.init)
            + ["\(home)/.local/bin", "\(home)/.claude/local", "/opt/homebrew/bin", "/usr/local/bin"]
        return candidates
            .map { URL(filePath: $0).appending(path: name).path }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static let marker = "__PARABOLIC_ENV__"

    private static func load() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let shell = env["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(filePath: shell)
        // Interactive too: many people set PATH in .zshrc, which a login-only shell skips.
        process.arguments = ["-l", "-i", "-c", "printf '\(marker)'; /usr/bin/env -0"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return env }
        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: watchdog)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: marker)?.upperBound else { return env }
        for pair in text[start...].split(separator: "\0") {
            guard let eq = pair.firstIndex(of: "=") else { continue }
            env[String(pair[..<eq])] = String(pair[pair.index(after: eq)...])
        }
        for shellOnly in ["PWD", "OLDPWD", "SHLVL", "_"] { env[shellOnly] = nil }
        return env
    }
}
