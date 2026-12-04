/// Decides how a terminal key press and the GTK input method's signals
/// combine, for the Linux app.
///
/// Every key event goes through the input method first (it needs presses and
/// releases to work). The input method then commits text, starts or ends a
/// preedit (a dead key, or a word being composed in a CJK input method), or
/// does nothing. Plain typing commits during the key press: that text must
/// travel with the key event, so libghostty knows which key produced it.
/// Text committed any other way (finishing a composition, an on-screen
/// keyboard) is sent on its own. Input methods order these signals
/// differently (ibus commits before ending the preedit, the simple one the
/// other way round), hence the phase. This follows Ghostty's own GTK app.
public struct InputMethodState: Equatable, Sendable {
    /// What kind of key event is being handled.
    public enum Phase: Equatable, Sendable {
        /// Not inside a key event.
        case idle
        /// A press, with no composition in progress when it began.
        case plainPress
        /// A press that began during a composition.
        case composingPress
        case release
    }

    public private(set) var composing = false
    public private(set) var phase = Phase.idle
    /// Text committed during a plain press, to send with that key.
    public private(set) var keyText: String?

    public init() {}

    public mutating func keyBegan(isRelease: Bool) {
        phase = isRelease ? .release : composing ? .composingPress : .plainPress
    }

    /// After the input method filtered the key: true if it consumed it, so
    /// the terminal must not see it.
    public func swallowsKey(inputMethodHandled handled: Bool) -> Bool {
        // Handled but neither composing nor committing text: the input
        // method did something of its own (an emoji picker, say).
        handled && (composing || phase == .composingPress || keyText == nil)
    }

    /// The text to send with the key: what the input method committed, or
    /// else the key's own character. GTK reports Ctrl-Shift-1 with no
    /// text, so the keyval's character fills in. Control characters are
    /// left to libghostty's key encoder.
    public func text(keyvalCodepoint: UInt32) -> String? {
        if let keyText { return keyText }
        guard keyvalCodepoint >= 0x20, let scalar = Unicode.Scalar(keyvalCodepoint) else { return nil }
        return String(Character(scalar))
    }

    public mutating func keyEnded() {
        phase = .idle
        keyText = nil
    }

    public mutating func preeditStarted() {
        composing = true
        keyText = nil
    }

    /// Any change means composing, even right after a commit: fcitx5-hangul
    /// commits one syllable and starts the next without a preedit-start.
    public mutating func preeditChanged() {
        composing = true
    }

    public mutating func preeditEnded() {
        composing = false
    }

    /// An input method commit. Returns the text to send on its own, or nil
    /// when it belongs to the plain key press being handled.
    public mutating func commit(_ text: String) -> String? {
        if phase == .plainPress {
            keyText = text
            return nil
        }
        composing = false
        return text
    }
}
