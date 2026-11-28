import Foundation

/// What a pane shows.
public enum PaneKind: String, Codable, Sendable {
    case terminal
    case browser
}

/// A browser pane's state that outlives the web view: enough to reopen it.
public struct BrowserPane: Codable, Equatable, Sendable {
    /// The page it shows (or last showed). Empty for a blank page.
    public var url: String

    public init(url: String = "") {
        self.url = url
    }
}

public enum BrowserAddress {
    /// Turn what someone typed in the URL field (or passed to
    /// `glassmux browser open`) into a URL to load. Local addresses get
    /// http, because dev servers rarely have TLS; other bare hosts get https.
    /// Returns nil for text that isn't an address.
    public static func normalize(_ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        if text.hasPrefix("about:") { return text }
        if let scheme = text.range(of: "://") {
            let name = text[..<scheme.lowerBound].lowercased()
            guard ["http", "https", "file"].contains(name), text[scheme.upperBound...].count > 0 else { return nil }
            return text
        }
        let host = hostPart(text)
        if isLocal(host) { return "http://" + text }
        // A bare word ("dashboard") is more likely a typo than a host.
        guard host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        return "https://" + text
    }

    /// The host of a scheme-less address: before any path, query or port.
    private static func hostPart(_ text: String) -> String {
        let end = text.firstIndex { "/?#".contains($0) } ?? text.endIndex
        let hostAndPort = text[..<end]
        if hostAndPort.hasPrefix("[") {  // IPv6 literal
            return String(hostAndPort.prefix { $0 != "]" }.dropFirst())
        }
        return String(hostAndPort.split(separator: ":", maxSplits: 1).first ?? "").lowercased()
    }

    private static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host == "::1" {
            return true
        }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { UInt8($0) != nil }
    }
}

/// Page zoom steps for ⌘+ / ⌘- / ⌘0 in a browser pane. WebKit doesn't
/// handle those keys itself; browsers implement zoom in the app.
public enum BrowserZoom {
    /// Safari's steps, so zooming feels the same.
    public static let levels: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    /// The next level above `current`, or the largest.
    public static func zoomIn(from current: Double) -> Double {
        levels.first { $0 > current + 0.001 } ?? levels.last!
    }

    /// The next level below `current`, or the smallest.
    public static func zoomOut(from current: Double) -> Double {
        levels.last { $0 < current - 0.001 } ?? levels.first!
    }
}
