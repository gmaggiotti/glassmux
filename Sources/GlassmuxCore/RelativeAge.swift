import Foundation

/// Compact ages for the sidebar: "now", "42s", "5m", "3h", "2d".
public enum RelativeAge {
    public static func format(since: Date, now: Date = Date()) -> String {
        let seconds = Int(max(now.timeIntervalSince(since), 0))
        switch seconds {
        case ..<5: return "now"
        case ..<60: return "\(seconds)s"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86400: return "\(seconds / 3600)h"
        default: return "\(seconds / 86400)d"
        }
    }
}
