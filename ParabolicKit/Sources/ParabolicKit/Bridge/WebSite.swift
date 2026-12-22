import Darwin
import Foundation

/// What a permission to browse covers: one host name, on any port, with or without `www.`. A
/// subdomain is a site of its own, since on some domains each belongs to someone else.
public struct WebSite: Hashable, Sendable, CustomStringConvertible {
    public let description: String

    /// nil for an address that comes from no server, such as `about:blank`.
    public init?(_ url: URL) {
        // A blob belongs to the site in the rest of its address.
        let url = url.scheme?.lowercased() == "blob" ? URL(string: String(url.absoluteString.dropFirst(5))) : url
        guard let url, ["http", "https"].contains(url.scheme?.lowercased()), var host = url.host()?.lowercased() else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard !host.isEmpty else { return nil }
        description = host
    }

    /// Served by this Mac: `localhost`, any name under it, or a loopback address.
    public var isOnThisMac: Bool {
        if description == "localhost" || description.hasSuffix(".localhost") { return true }
        var four = in_addr(), six = in6_addr()
        if inet_pton(AF_INET, description, &four) == 1 { return UInt32(bigEndian: four.s_addr) >> 24 == 127 }
        guard inet_pton(AF_INET6, description, &six) == 1 else { return false }
        return withUnsafeBytes(of: six) { $0.dropLast().allSatisfy { $0 == 0 } && $0.last == 1 }
    }
}
