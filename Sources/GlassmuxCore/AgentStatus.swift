/// What an agent workspace is doing, as reported by its hooks.
public enum AgentStatus: String, Codable, Sendable, CaseIterable {
    case starting
    case working
    case waiting
    case idle
    case exited

    /// Parse a status name as typed by a user or script (`glassmux report`).
    /// "done" is accepted as an alias for idle, matching the Rust version.
    public init?(parsing text: String) {
        if text == "done" {
            self = .idle
        } else if let status = AgentStatus(rawValue: text) {
            self = status
        } else {
            return nil
        }
    }
}
