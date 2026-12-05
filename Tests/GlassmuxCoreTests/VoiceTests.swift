import Foundation
import Testing

@testable import GlassmuxCore

@MainActor
struct StubSpeechEngineTests {
    @Test func deliversItsTextOnStop() {
        let engine = StubSpeechEngine(text: "run the tests")
        var events: [SpeechEvent] = []
        engine.start(vocabulary: ["socket-api"]) { events.append($0) }
        #expect(events.isEmpty)
        engine.stop()
        #expect(events == [.final("run the tests")])
        engine.stop()  // nothing is listening any more
        #expect(events.count == 1)
    }

    @Test func cancelDropsTheResult() {
        let engine = StubSpeechEngine(text: "hi")
        var events: [SpeechEvent] = []
        engine.start(vocabulary: []) { events.append($0) }
        engine.cancel()
        engine.stop()
        #expect(events.isEmpty)
    }
}

struct VoiceDraftTests {
    @Test func partialsThenFinalMoveToEditing() {
        var draft = VoiceDraft(target: "socket-api")
        draft.apply(.partial("run"))
        #expect(draft.text == "run" && draft.phase == .listening)
        draft.apply(.final("run the tests"))
        #expect(draft.text == "run the tests" && draft.phase == .editing)
        // A late partial must not overwrite what the user may be editing.
        draft.apply(.partial("run the"))
        #expect(draft.text == "run the tests")
    }

    @Test func sendsTrimmedTextToTheTargetWithoutForce() throws {
        var draft = VoiceDraft(target: "socket-api")
        draft.apply(.final("  run the tests \n"))
        let request = try draft.sendRequest().get()
        #expect(request == SendRequest(target: .name("socket-api"), text: "run the tests"))
        #expect(!request.force && request.submit)
    }

    @Test func needsATargetAndText() {
        var draft = VoiceDraft(target: nil)
        draft.apply(.final("hi"))
        #expect(throws: GlassmuxError("pick an agent to send to")) { try draft.sendRequest().get() }
        draft.target = "ui"
        draft.text = "   "
        #expect(throws: GlassmuxError("nothing to send yet")) { try draft.sendRequest().get() }
    }

    @Test func autoSendOnlyAfterACleanTranscript() {
        var draft = VoiceDraft(target: "ui")
        #expect(!draft.sendsOnRelease(autoSend: true))  // still listening
        draft.apply(.final("hi"))
        #expect(draft.sendsOnRelease(autoSend: true))
        #expect(!draft.sendsOnRelease(autoSend: false))
        var failed = VoiceDraft(target: "ui")
        failed.apply(.failed("no microphone"))
        #expect(!failed.sendsOnRelease(autoSend: true))
        var nobody = VoiceDraft(target: nil)
        nobody.apply(.final("hi"))
        #expect(!nobody.sendsOnRelease(autoSend: true))
    }

    @Test func relistenKeepsTheTarget() {
        var draft = VoiceDraft(target: "ui")
        draft.apply(.final("hi"))
        draft.error = "ui is blocked on a prompt"
        draft.relisten()
        #expect(draft == VoiceDraft(target: "ui"))
    }
}

struct VoiceTargetTests {
    let launch = AgentLaunch(
        agent: "claude", prompt: nil,
        workdir: .init(dir: URL(fileURLWithPath: "/w"), repo: nil, branch: nil))

    @Test func focusedAgentAndNamesInSidebarOrder() {
        var list = WorkspaceList()
        let (_, shell) = list.add(name: "shell-1")
        let (_, api) = list.add(name: "socket-api", agent: launch)
        let (_, webShell) = list.add(name: "web")
        let ui = list.splitFocused(.right, agent: launch, agentName: "ui")!
        #expect(list.agentNames == ["socket-api", "ui"])

        list.focus(pane: ui)
        #expect(list.focusedAgentName == "ui")
        list.focus(pane: webShell)
        #expect(list.focusedAgentName == nil)  // a plain shell: the panel asks
        list.focus(pane: api)
        #expect(list.focusedAgentName == "socket-api")
        list.focus(pane: shell)
        #expect(list.focusedAgentName == nil)
    }
}
