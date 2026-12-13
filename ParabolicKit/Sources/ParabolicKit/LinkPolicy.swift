import Foundation

/// Which links in agent output may be clicked. Agent text is untrusted: a `file:`, custom-scheme or
/// script link could open an app or a local file, so only web and mail links survive.
public enum LinkPolicy {
    static let allowedSchemes: Set<String> = ["http", "https", "mailto"]

    public static func url(_ destination: String?) -> URL? {
        guard let url = destination.flatMap(URL.init(string:)),
              let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme) else { return nil }
        return url
    }
}
