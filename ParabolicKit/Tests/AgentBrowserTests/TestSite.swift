import Foundation
import Network

/// A web server on a free port of this machine.
final class TestSite: Sendable {
    struct Request: Sendable { let path: String, query: String, cookie: String? }
    struct Response: Sendable {
        var status = "200 OK", type = "text/html; charset=utf-8", headers: [String] = [], body = ""
        static func page(_ title: String, _ body: String) -> Response {
            Response(body: "<!doctype html><title>\(title)</title><body>\(body)</body>")
        }
    }

    private let listener: NWListener
    var root: URL { URL(string: "http://localhost:\(listener.port!.rawValue)/")! }
    func url(_ path: String) -> URL { URL(string: path, relativeTo: root)!.absoluteURL }

    init(_ respond: @escaping @Sendable (Request) -> Response?) async throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                let lines = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n")
                let target = lines[0].split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let parts = target.split(separator: "?", maxSplits: 1).map(String.init)
                let cookie = lines.first { $0.lowercased().hasPrefix("cookie: ") }.map { String($0.dropFirst(8)) }
                // No response leaves the browser waiting.
                guard let response = respond(Request(path: parts[0], query: parts.count > 1 ? parts[1] : "", cookie: cookie)) else { return }
                let head = ["HTTP/1.1 \(response.status)", "Content-Type: \(response.type)",
                            "Content-Length: \(response.body.utf8.count)", "Connection: close"] + response.headers
                connection.send(content: Data((head.joined(separator: "\r\n") + "\r\n\r\n" + response.body).utf8),
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        let listener = listener
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { if case .ready = $0 { ready.resume() } }
            listener.start(queue: .global())
        }
    }

    deinit { listener.cancel() }
}
