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

    /// `leadsSession` gives it a session of its own as well, for `ProcessTree` to find its jobs by.
    static func spawn(executable: String, arguments: [String], environment: [String: String],
                      directory: URL, leadsSession: Bool = false) throws -> ChildProcess {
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
        // A new session's leader leads a group too, and may not be moved to another.
        let leads = leadsSession ? POSIX_SPAWN_SETSID : POSIX_SPAWN_SETPGROUP
        posix_spawnattr_setflags(&attributes, Int16(leads | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK))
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

    struct Exit: Sendable {
        let status: Int32
        /// The last bytes the child wrote to stderr.
        let stderr: String
    }

    /// Feeds each stdout line to `body` until the child exits. Exit, not pipe EOF, ends the read: a
    /// grandchild that inherited stdout or stderr (a dev server a tool started) can hold the pipes
    /// open long after the child is gone.
    func readUntilExit(_ body: (String) -> Void) async -> Exit {
        let out = PipeReader(stdout), err = PipeReader(stderr)
        let status = Task { await waitForExit() }
        let closer = Task {
            _ = await status.value
            // Time for the readers to drain what the child wrote just before it exited.
            try? await Task.sleep(for: .milliseconds(300))
            out.close()
            err.close()
        }
        async let tail = Self.tail(of: err.chunks)
        var lines = LineSplitter()
        for await chunk in out.chunks { lines.split(chunk).forEach(body) }
        if let last = lines.rest { body(last) }
        let stderr = await tail
        closer.cancel()
        return Exit(status: await status.value, stderr: stderr)
    }

    /// Exit status from waitpid, on a thread of its own so it never waits on the pipes.
    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
                continuation.resume(returning: status)
            }
        }
    }

    private static func tail(of chunks: AsyncStream<[UInt8]>, limit: Int = 8192) async -> String {
        var tail: [UInt8] = []
        for await chunk in chunks {
            tail.append(contentsOf: chunk)
            if tail.count > limit * 2 { tail.removeFirst(tail.count - limit) }
        }
        return String(decoding: tail.suffix(limit), as: UTF8.self)
    }
}

/// Cuts a byte stream into lines. Splits on 0x0A only: JSON text may legally contain U+2028, which
/// `AsyncLineSequence` would treat as a line break.
struct LineSplitter {
    private var partial: [UInt8] = []

    /// The lines this chunk completes.
    mutating func split(_ chunk: [UInt8]) -> [String] {
        var lines: [String] = []
        var rest = chunk[...]
        while let newline = rest.firstIndex(of: 0x0A) {
            partial.append(contentsOf: rest[..<newline])
            lines.append(String(decoding: partial, as: UTF8.self))
            partial.removeAll(keepingCapacity: true)
            rest = rest[(newline + 1)...]
        }
        partial.append(contentsOf: rest)
        return lines
    }

    /// A last line the stream ended without finishing.
    var rest: String? { partial.isEmpty ? nil : String(decoding: partial, as: UTF8.self) }
}

/// Drains a pipe or socket from a dispatch source rather than a blocked thread, so it can be closed
/// while another process still holds the other end.
final class PipeReader: Sendable {
    let chunks: AsyncStream<[UInt8]>
    private let source: any DispatchSourceRead

    init(_ handle: FileHandle) {
        let fd = handle.fileDescriptor
        let (chunks, continuation) = AsyncStream<[UInt8]>.makeStream()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "ChildProcess.pipe"))
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 65536)
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                continuation.yield(Array(buffer[..<n]))
            } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                source.cancel()
            }
        }
        // Holding the handle keeps the descriptor open until the source stops reading it.
        source.setCancelHandler { [handle] in
            _ = handle
            continuation.finish()
        }
        source.activate()
        self.chunks = chunks
        self.source = source
    }

    func close() { source.cancel() }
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
    static let command = "printf '\(marker)'; /usr/bin/env -0"

    private static func load() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        // Interactive too: many people set PATH in .zshrc, which a login-only shell skips.
        if let captured = capture(shell: Shells.login, arguments: ["-l", "-i", "-c", command], environment: env, timeout: .seconds(10)) {
            env.merge(captured) { $1 }
        } else {
            env["PATH"] = fallbackPATH(current: env["PATH"], home: FileManager.default.homeDirectoryForCurrentUser.path)
        }
        for shellOnly in ["PWD", "OLDPWD", "SHLVL", "_"] { env[shellOnly] = nil }
        return env
    }

    /// Runs `shell` in a session of its own and parses what `command` printed, or returns nil if it
    /// failed or overran `timeout`. Reading stops once the shell exits, and any background job an rc
    /// file started is then killed. A daemon it left behind on purpose, such as `ssh-agent`, stays:
    /// the variables may point at it.
    static func capture(shell: String, arguments: [String], environment: [String: String],
                        timeout: Duration) -> [String: String]? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let child = try? ChildProcess.spawn(executable: shell, arguments: arguments,
                                                  environment: environment, directory: home,
                                                  leadsSession: true) else { return nil }
        // Before anything reaps the shell and frees its pid.
        let leader = ProcessTree.entry(for: child.pid)
        try? child.stdin.close()
        defer {
            if let leader { ProcessTree.end(under: [leader], grace: .zero) }
            var status: Int32 = 0
            while waitpid(child.pid, &status, 0) == -1 && errno == EINTR {}
        }
        guard let output = readUntilExit(child, deadline: .now + timeout) else { return nil }

        let text = String(decoding: output, as: UTF8.self)
        guard let start = text.range(of: marker)?.upperBound else { return nil }
        var env: [String: String] = [:]
        for pair in text[start...].split(separator: "\0") {
            guard let eq = pair.firstIndex(of: "=") else { continue }
            env[String(pair[..<eq])] = String(pair[pair.index(after: eq)...])
        }
        return env
    }

    /// Stdout until EOF or, once the child has exited, until the pipe is drained; nil past the deadline.
    /// Stderr is read and dropped so rc-file noise can't fill its pipe and stall the shell.
    private static func readUntilExit(_ child: ChildProcess, deadline: ContinuousClock.Instant) -> [UInt8]? {
        var fds = [pollfd(fd: child.stdout.fileDescriptor, events: Int16(POLLIN), revents: 0),
                   pollfd(fd: child.stderr.fileDescriptor, events: Int16(POLLIN), revents: 0)]
        var output: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: 65536)
        var exited = false
        while true {
            if !exited {
                var status: Int32 = 0
                exited = waitpid(child.pid, &status, WNOHANG) == child.pid
            }
            let remaining = deadline - .now
            guard remaining > .zero else { return nil }
            let wait = exited ? 0 : Int32(min(remaining, .milliseconds(50)) / .milliseconds(1))
            let ready = poll(&fds, nfds_t(fds.count), wait)
            if ready < 0 && errno == EINTR { continue }
            if ready <= 0 {
                if exited || ready < 0 { return output }
                continue
            }
            for i in fds.indices where fds[i].revents != 0 && fds[i].fd >= 0 {
                let n = buffer.withUnsafeMutableBytes { read(fds[i].fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    if i == 0 { output.append(contentsOf: buffer[..<n]) }
                } else if n == 0 || errno != EINTR {
                    if i == 0 { return output }
                    fds[i].fd = -1
                }
            }
        }
    }

    /// PATH when the login shell can't be read: where the Claude installer, Homebrew and npm put CLIs,
    /// ahead of whatever PATH the app inherited.
    static func fallbackPATH(current: String?, home: String) -> String {
        let inherited = (current ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] + inherited)
            .filter { seen.insert($0).inserted }
            .joined(separator: ":")
    }
}
