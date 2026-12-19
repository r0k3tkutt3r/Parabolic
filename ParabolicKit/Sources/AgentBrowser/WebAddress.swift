import Foundation

/// What a typed address means: `localhost:3000` and `example.com` are pages too.
nonisolated public enum WebAddress {
    public static func url(_ typed: String) -> URL? {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, !typed.contains(where: \.isWhitespace) else { return nil }
        let hasScheme = typed.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:\/\//) != nil
        guard let url = URL(string: hasScheme ? typed : "https://\(typed)"), let host = url.host(), !host.isEmpty,
              ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        // Servers on this machine or by number seldom have a certificate.
        let isLocal = host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost")
            || host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }
        return hasScheme || !isLocal ? url : URL(string: "http://\(typed)")
    }
}

/// What an address field holds while it's edited. A refused address stays for correcting, and is
/// replaced by the page's address only when the user cancels it or a corrected one is opened.
nonisolated public struct AddressEntry: Equatable, Sendable {
    public static let refusal = "That isn't a web address. Try localhost:3000 or example.com."

    public private(set) var text: String
    public private(set) var isRefused = false

    /// Shown under the field while the typed address is refused.
    public var message: String? { isRefused ? Self.refusal : nil }

    public init(page address: String = "") { text = address }

    public mutating func type(_ typed: String) {
        text = typed
        if WebAddress.url(typed) != nil { isRefused = false }
    }

    /// The page to open, or nil with the text kept and the refusal shown.
    public mutating func submit() -> URL? {
        let url = WebAddress.url(text)
        isRefused = url == nil
        return url
    }

    /// Escape: back to the page's own address.
    public mutating func cancel(page address: String) {
        text = address
        isRefused = false
    }

    /// The field lost focus, or the page's address changed. A refused address is kept either way.
    public mutating func follow(page address: String) {
        if !isRefused { text = address }
    }
}
