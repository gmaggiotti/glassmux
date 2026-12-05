import Foundation
import Testing

@testable import GlassmuxCore

@MainActor
struct StubSpeechEngineTests {
    @Test func deliversItsTextOnStop() {
        let engine = StubSpeechEngine(text: "run the tests")
        var events: [SpeechEvent] = []
        engine.start(vocabulary: ["socket-api"]) { events.append($0) }
        #expect(events == [.partial("run the tests")])
        engine.stop()
        #expect(events == [.partial("run the tests"), .final("run the tests")])
        engine.stop()  // nothing is listening any more
        #expect(events.count == 2)
    }

    @Test func cancelDropsTheResult() {
        let engine = StubSpeechEngine(text: "hi")
        var events: [SpeechEvent] = []
        engine.start(vocabulary: []) { events.append($0) }
        engine.cancel()
        engine.stop()
        #expect(events == [.partial("hi")])
    }
}

struct VoiceDraftTests {
    @Test func partialsThenFinalMoveToEditing() {
        var draft = VoiceDraft(target: .agent("socket-api"))
        draft.apply(.partial("run"))
        #expect(draft.text == "run" && draft.phase == .listening)
        draft.apply(.final("run the tests"))
        #expect(draft.text == "run the tests" && draft.phase == .editing)
        // A late partial must not overwrite what the user may be editing.
        draft.apply(.partial("run the"))
        #expect(draft.text == "run the tests")
    }

    @Test func sendsTrimmedTextToTheTargetWithoutForce() throws {
        var draft = VoiceDraft(target: .agent("socket-api"))
        draft.apply(.final("  run the tests \n"))
        let request = try draft.sendRequest().get()
        #expect(request == SendRequest(target: .name("socket-api"), text: "run the tests"))
        #expect(!request.force && request.submit)
    }

    @Test func needsATargetAndText() {
        var draft = VoiceDraft(target: nil)
        draft.apply(.final("hi"))
        #expect(throws: GlassmuxError("pick where to send it")) { try draft.sendRequest().get() }
        draft.target = .agent("ui")
        draft.text = "   "
        #expect(throws: GlassmuxError("nothing to send yet")) { try draft.sendRequest().get() }
    }

    @Test func autoSendOnlyAfterACleanTranscript() {
        var draft = VoiceDraft(target: .agent("ui"))
        #expect(!draft.sendsOnRelease(autoSend: true))  // still listening
        draft.apply(.final("hi"))
        #expect(draft.sendsOnRelease(autoSend: true))
        #expect(!draft.sendsOnRelease(autoSend: false))
        var failed = VoiceDraft(target: .agent("ui"))
        failed.apply(.failed("no microphone"))
        #expect(!failed.sendsOnRelease(autoSend: true))
        var nobody = VoiceDraft(target: nil)
        nobody.apply(.final("hi"))
        #expect(!nobody.sendsOnRelease(autoSend: true))
    }

    @Test func relistenKeepsTheTarget() {
        var draft = VoiceDraft(target: .agent("ui"))
        draft.apply(.final("hi"))
        draft.error = "ui is blocked on a prompt"
        draft.relisten()
        #expect(draft == VoiceDraft(target: .agent("ui")))
    }
}

struct VoiceTargetTests {
    let launch = AgentLaunch(
        agent: "claude", prompt: nil,
        workdir: .init(dir: URL(fileURLWithPath: "/w"), repo: nil, branch: nil))

    @Test func focusedPaneAndNamesInSidebarOrder() {
        var list = WorkspaceList()
        let (_, shell) = list.add(name: "shell-1")
        let (_, api) = list.add(name: "socket-api", agent: launch)
        let (_, webShell) = list.add(name: "web")
        let ui = list.splitFocused(.right, agent: launch, agentName: "ui")!
        #expect(list.agentNames == ["socket-api", "ui"])

        list.focus(pane: ui)
        #expect(list.focusedVoiceTarget == VoiceTarget(send: .pane(ui), label: "ui"))
        // A plain shell is a target too: voice types where you're looking.
        list.focus(pane: webShell)
        #expect(list.focusedVoiceTarget == VoiceTarget(send: .pane(webShell), label: "web · pane \(webShell)"))
        list.focus(pane: shell)
        #expect(list.focusedVoiceTarget == VoiceTarget(send: .pane(shell), label: "shell-1"))
        list.focus(pane: api)
        #expect(list.focusedVoiceTarget?.label == "socket-api")
        let browser = list.openBrowser(.down, url: "http://localhost:3000", beside: api)!
        list.focus(pane: browser)
        #expect(list.focusedVoiceTarget == nil)
    }
}

struct VoiceAddressTests {
    let agents = ["socket-api", "agent-1", "ui", "fix"]

    func resolve(_ s: String) -> VoiceAddress.Resolved? {
        VoiceAddress.resolve(s, agents: agents)
    }

    @Test func nameThenCommaAddressesTheAgent() {
        #expect(resolve("socket-api, run the tests") == .init(agent: "socket-api", text: "run the tests"))
        #expect(resolve("Socket API, run the tests.") == .init(agent: "socket-api", text: "run the tests."))
        #expect(resolve("socket dash api: run the tests") == .init(agent: "socket-api", text: "run the tests"))
        #expect(resolve("UI. Make the button blue") == .init(agent: "ui", text: "Make the button blue"))
    }

    @Test func spelledNumbersAndJoinedWords() {
        #expect(resolve("agent one, hi") == .init(agent: "agent-1", text: "hi"))
        #expect(resolve("Agent 1, hi") == .init(agent: "agent-1", text: "hi"))
        #expect(resolve("agent1, hi") == .init(agent: "agent-1", text: "hi"))
    }

    @Test func justTheNameLeavesNoText() {
        #expect(resolve("socket api") == .init(agent: "socket-api", text: ""))
    }

    @Test func noBreakMeansNoAddress() {
        // "fix" is an agent, but this is a sentence, not an address.
        #expect(resolve("fix the bug in the parser") == nil)
        #expect(resolve("run the tests") == nil)
        #expect(resolve("nobody, run the tests") == nil)
        #expect(resolve(", hi") == nil)
    }

    @Test func ambiguousNamesAddressNobody() {
        #expect(VoiceAddress.resolve("socket api, hi", agents: ["socket-api", "socket_api"]) == nil)
    }

    @Test func aPauseAfterTheOpeningWordsBecomesAComma() {
        let words = [
            VoiceAddress.TimedWord("socket", start: 0, duration: 0.3),
            .init("api", start: 0.35, duration: 0.3),
            .init("run", start: 1.2, duration: 0.2),
            .init("the", start: 1.45, duration: 0.1),
            .init("tests", start: 1.6, duration: 0.3),
        ]
        #expect(VoiceAddress.withPauses(words) == "socket api, run the tests")
        // Already punctuated: no double comma. Late pauses: left alone.
        let punctuated = [
            VoiceAddress.TimedWord("ui,", start: 0, duration: 0.2), .init("hi", start: 1, duration: 0.2),
        ]
        #expect(VoiceAddress.withPauses(punctuated) == "ui, hi")
        let late = (0..<6).map {
            VoiceAddress.TimedWord("w\($0)", start: Double($0) * ($0 == 5 ? 2 : 0.3), duration: 0.2)
        }
        #expect(VoiceAddress.withPauses(late) == "w0 w1 w2 w3 w4 w5")
    }

    @Test func bestTranscriptKeepsPunctuationUnlessAPauseAddresses() {
        let words = [
            VoiceAddress.TimedWord("socket", start: 0, duration: 0.3),
            .init("api", start: 0.35, duration: 0.3),
            .init("run", start: 1.2, duration: 0.2),
        ]
        // Punctuated and already addressed: keep it as is.
        #expect(
            VoiceAddress.bestTranscript(formatted: "Socket API, run.", words: words, agents: agents)
                == "Socket API, run.")
        // No comma, but a pause after the name: the pause addresses.
        #expect(
            VoiceAddress.bestTranscript(formatted: "Socket API run", words: words, agents: agents)
                == "socket api, run")
        // No one addressed either way: the punctuated text.
        let plain = [VoiceAddress.TimedWord("make", start: 0, duration: 0.2), .init("it", start: 1, duration: 0.2)]
        #expect(VoiceAddress.bestTranscript(formatted: "Make it.", words: plain, agents: agents) == "Make it.")
    }

    @Test func spokenFormsForTheRecognizer() {
        #expect(VoiceAddress.spokenForms(of: ["socket-api", "ui"]) == ["socket-api", "socket api", "ui"])
    }

    @Test func draftRoutesBySpokenNameElseFallback() throws {
        var draft = VoiceDraft(target: .agent("ui"))
        draft.apply(.partial("socket api"), agents: agents)
        #expect(draft.target == .agent("socket-api") && draft.text == "")
        draft.apply(.final("socket api, run the tests"), agents: agents)
        #expect(draft.target == .agent("socket-api") && draft.text == "run the tests")

        var shell = VoiceDraft(target: VoiceTarget(send: .pane(3), label: "shell-1"))
        shell.apply(.final("ls -la"), agents: agents)
        #expect(try shell.sendRequest().get() == SendRequest(target: .pane(3), text: "ls -la"))
        shell.apply(.final("ui, make it blue"), agents: agents)
        #expect(try shell.sendRequest().get() == SendRequest(target: .name("ui"), text: "make it blue"))

        var plain = VoiceDraft(target: .agent("ui"))
        plain.apply(.final("make it blue"), agents: agents)
        #expect(plain.target == .agent("ui") && plain.text == "make it blue")

        // Said a name, then held the key again without one: same agent.
        draft.relisten()
        draft.apply(.final("and the lint"), agents: agents)
        #expect(draft.target == .agent("socket-api") && draft.text == "and the lint")
    }
}
