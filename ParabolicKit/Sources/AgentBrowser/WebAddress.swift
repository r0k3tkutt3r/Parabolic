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
