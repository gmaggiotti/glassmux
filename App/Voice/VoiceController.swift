import AppKit
import Carbon.HIToolbox
import GlassmuxCore
import SwiftUI

/// Push-to-talk: hold ⌥Space in the window, speak, release, and it's typed
/// into the focused pane (agent or shell) and submitted, through the same
/// path as `glassmux send` (which refuses a blocked agent). Starting with an
/// agent's name ("socket-api, run the tests") sends there instead. The
/// panel stays open only when something needs a look (a refusal, nothing
/// heard), or always with Send on Release turned off.
@MainActor
final class VoiceController: NSObject {
    private let workspaces: WorkspaceController
    private weak var window: NSWindow?
    private let engine: SpeechEngine
    private let model = VoicePanelModel()
    private let host: NSHostingView<VoicePanelView>
    private let panel: VoicePanel
    private var monitor: Any?
    /// The engine is listening (⌥Space held, or the toolbar mic clicked).
    private var listening = false {
        didSet { if listening != oldValue { onListeningChange?(listening) } }
    }
    /// The toolbar shows a live mic while listening.
    var onListeningChange: ((Bool) -> Void)?

    init(workspaces: WorkspaceController, window: NSWindow) {
        self.workspaces = workspaces
        self.window = window
        // `-voiceEngine stub` (with `-voiceStubText …`) hears fixed text, for
        // checking the panel without a microphone.
        let defaults = UserDefaults.standard
        engine =
            defaults.string(forKey: "voiceEngine") == "stub"
            ? StubSpeechEngine(text: defaults.string(forKey: "voiceStubText") ?? "say hi")
            : AppleSpeechEngine()
        host = NSHostingView(rootView: VoicePanelView(model: model))
        panel = VoicePanel(content: host)
        super.init()
        model.onSend = { [weak self] in self?.send() }
        model.onResize = { [weak self] in self?.layout() }
        panel.onCancel = { [weak self] in self?.cancel() }
        // A local monitor sees keys before the terminal view does, so ⌥Space
        // never reaches the shell, and key-up arrives even mid-repeat.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let (type, keyCode, flags, repeated) = (event.type, event.keyCode, event.modifierFlags, event.isARepeat)
            let windowNumber = event.windowNumber
            let taken = MainActor.assumeIsolated {
                self?.handle(type, keyCode, flags, repeated, windowNumber) == true
            }
            return taken ? nil : event
        }
        // Switching apps while holding the key: its key-up goes elsewhere.
        NotificationCenter.default.addObserver(
            self, selector: #selector(appResigned), name: NSApplication.didResignActiveNotification, object: nil)
    }

    // MARK: - Keys

    /// Whether the key is push-to-talk's (and so never reaches the terminal).
    private func handle(
        _ type: NSEvent.EventType, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags, _ repeated: Bool,
        _ windowNumber: Int
    ) -> Bool {
        let modifiers = flags.intersection([.command, .option, .control, .shift])
        if Int(keyCode) == kVK_Space {
            if type == .keyDown, modifiers == .option {
                // Only in the main window or the panel, not sheets or alerts.
                guard windowNumber == window?.windowNumber || windowNumber == panel.windowNumber else { return false }
                if !listening, !repeated { begin(byKey: true) }
                return true
            }
            // Released, even if ⌥ was let go first. (A click-started
            // session ignores Space: it's typing in the terminal.)
            if type == .keyUp, listening, model.byKey {
                finish()
                return true
            }
        }
        if type == .keyDown, Int(keyCode) == kVK_Escape, listening {
            cancel()
            return true
        }
        return false
    }

    @objc private func appResigned() {
        if listening { finish() }
    }

    // MARK: - Listening

    /// The toolbar mic: click to start listening, click again to send.
    /// The same as holding ⌥Space, for when a hand is on the mouse.
    @objc func toggleListening(_: Any?) {
        if listening { finish() } else { begin(byKey: false) }
    }

    private func begin(byKey: Bool) {
        model.byKey = byKey
        let list = workspaces.list
        model.agents = list.agentNames
        if panel.isVisible {
            model.draft.relisten()  // held again with the panel open: same target
        } else {
            model.focused = list.focusedVoiceTarget
            model.draft = VoiceDraft(target: model.focused)
        }
        listening = true
        show()
        engine.start(vocabulary: model.agents) { [weak self] event in self?.heard(event) }
    }

    private func finish() {
        listening = false
        engine.stop()
    }

    private func heard(_ event: SpeechEvent) {
        model.draft.apply(event, agents: model.agents)
        if case .partial = event { return layout() }
        if model.draft.sendsOnRelease(autoSend: model.autoSend) {
            send()
        } else {
            startEditing()
        }
    }

    // MARK: - Panel

    private func send() {
        switch model.draft.sendRequest() {
        case let .failure(error):
            model.draft.error = error.message
        case let .success(request):
            let response = workspaces.handle(Request(.send(request)))
            if response.ok { return close() }
            model.draft.error = response.error ?? "glassmux couldn't send that"
        }
        startEditing()
    }

    private func cancel() {
        engine.cancel()
        listening = false
        close()
    }

    private func show() {
        guard let window else { return }
        if !panel.isVisible { window.addChildWindow(panel, ordered: .above) }
        layout()
        panel.orderFront(nil)
    }

    /// After release: the text field takes the keyboard for edits, Enter, Esc.
    private func startEditing() {
        layout()
        panel.makeKey()
        model.focusRequest += 1
    }

    private func close() {
        guard panel.isVisible else { return }
        window?.removeChildWindow(panel)
        panel.orderOut(nil)
        window?.makeKey()  // back to the pane that had focus
    }

    /// Centered near the bottom of the window, sized to its content.
    private func layout() {
        guard let window else { return }
        let size = host.fittingSize
        let frame = window.frame
        panel.setFrame(
            NSRect(x: frame.midX - size.width / 2, y: frame.minY + 32, width: size.width, height: size.height),
            display: true)
    }

    // MARK: - Menu

    @objc func toggleAutoSend(_: Any?) {
        model.autoSend.toggle()
    }
}

extension VoiceController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleAutoSend(_:)) { item.state = model.autoSend ? .on : .off }
        return true
    }
}
