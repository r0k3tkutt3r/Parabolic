import Darwin
import Foundation

// The MCP server each agent launches. It names its agent to the app, then carries bytes both ways:
// the app itself speaks MCP, over the socket.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("parabolic-mcp: \(message)\n".utf8))
    exit(1)
}

/// Copies until `source` ends; false when `sink` stops taking bytes.
@discardableResult
func pump(from source: Int32, to sink: Int32) -> Bool {
    var buffer = [UInt8](repeating: 0, count: 65536)
    while true {
        let count = read(source, &buffer, buffer.count)
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { return true }
        guard send(Array(buffer[..<count]), to: sink) else { return false }
    }
}

func send(_ bytes: [UInt8], to sink: Int32) -> Bool {
    var sent = 0
    while sent < bytes.count {
        let count = bytes[sent...].withUnsafeBytes { write(sink, $0.baseAddress, $0.count) }
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { return false }
        sent += count
    }
    return true
}

let environment = ProcessInfo.processInfo.environment
guard let agent = environment["PARABOLIC_AGENT_ID"], let path = environment["PARABOLIC_SOCKET"] else {
    fail("PARABOLIC_AGENT_ID and PARABOLIC_SOCKET must be set; Parabolic sets them when it starts an agent.")
}

var address = sockaddr_un()
address.sun_family = sa_family_t(AF_UNIX)
guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { fail("The socket path is too long: \(path)") }
withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }

let app = socket(AF_UNIX, SOCK_STREAM, 0)
let connected = withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(app, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
}
guard connected == 0 else { fail("Parabolic isn't listening at \(path): \(String(cString: strerror(errno)))") }
guard send(Array("\(agent)\n".utf8), to: app) else { fail("Parabolic hung up.") }

// Once the agent is done asking, the app still has answers to finish; it hangs up after the last one.
Thread.detachNewThread {
    pump(from: STDIN_FILENO, to: app)
    shutdown(app, SHUT_WR)
}
pump(from: app, to: STDOUT_FILENO)
