import Foundation

/// Describes how the Share Extension hands a file off to the main app.
/// The extension copies the file into its own Caches directory (both processes
/// can read it; the extension is sandboxed but the main app is not), then opens
/// a URL in the gshare:// scheme carrying the absolute path.
enum ShareHandoff {
    static let urlScheme = "gshare"
    static let urlHost = "share"

    /// Build the URL that signals the main app to start a share for `path`.
    static func url(forPath path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = urlScheme
        comps.host = urlHost
        comps.queryItems = [URLQueryItem(name: "path", value: path)]
        return comps.url
    }

    /// Extract a file path from a gshare:// URL, if valid.
    static func path(from url: URL) -> String? {
        guard url.scheme == urlScheme, url.host == urlHost else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "path" })?
            .value
    }

    /// The Share Extension stages files as "<uuid>-<originalName>" so staging
    /// can run twice on the same file without collision. This strips the prefix
    /// for user-facing display and for transport.
    static func displayName(_ stagedFilename: String) -> String {
        let uuidLen = 36
        guard stagedFilename.count > uuidLen + 1 else { return stagedFilename }
        let prefix = String(stagedFilename.prefix(uuidLen))
        let separatorIndex = stagedFilename.index(stagedFilename.startIndex,
                                                  offsetBy: uuidLen)
        guard UUID(uuidString: prefix) != nil,
              stagedFilename[separatorIndex] == "-" else {
            return stagedFilename
        }
        return String(stagedFilename.dropFirst(uuidLen + 1))
    }
}
