import AVFoundation
import GlassmuxCore
import Speech

/// Apple's recognizer, on the Mac only: `requiresOnDeviceRecognition`, so no
/// audio leaves the machine. Where on-device recognition isn't available
/// for the user's language, it says so rather than falling back to Apple's
/// servers.
@MainActor
final class AppleSpeechEngine: SpeechEngine {
    private let recognizer = SFSpeechRecognizer(locale: Locale.current)
    private var audio: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var onEvent: (@MainActor (SpeechEvent) -> Void)?
    /// The latest transcript, in case recognition ends without a final one.
    private var latest = ""
    /// Bumped per session, so a late callback from an old one is ignored.
    private var session = 0
    private var stopping = false

    func start(vocabulary: [String], onEvent: @escaping @MainActor (SpeechEvent) -> Void) {
        cancel()
        session += 1
        self.onEvent = onEvent
        latest = ""
        stopping = false
        let session = session
        Self.authorize { [weak self] problem in
            guard let self, self.session == session, self.onEvent != nil else { return }
            if let problem { return self.finish(with: .failed(problem)) }
            // Released while macOS was asking for permission (the first time).
            if self.stopping { return self.finish(with: .failed("Ready: hold ⌥Space and speak.")) }
            self.listen(vocabulary: vocabulary, session: session)
        }
    }

    func stop() {
        guard onEvent != nil else { return }
        stopping = true
        guard audio != nil else { return }  // still asking for permission
        stopAudio()
        request?.endAudio()
        // The final result normally follows within a moment; don't hang the
        // panel if it doesn't.
        let session = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.session == session else { return }
                self.finish(with: .final(self.latest))
            }
        }
    }

    func cancel() {
        onEvent = nil
        task?.cancel()
        stopAudio()
        task = nil
        request = nil
    }

    // MARK: -

    private func listen(vocabulary: [String], session: Int) {
        guard let recognizer, recognizer.supportsOnDeviceRecognition else {
            let language = Locale.current.localizedString(forIdentifier: Locale.current.identifier) ?? "your language"
            return finish(
                with: .failed(
                    "On-device speech recognition isn't available for \(language). glassmux never sends your voice to a server; add the language's dictation in System Settings → Keyboard → Dictation, or type here."
                ))
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = VoiceAddress.spokenForms(of: vocabulary)
        let audio = AVAudioEngine()
        let input = audio.inputNode
        Self.installTap(on: input, feeding: request)
        audio.prepare()
        do {
            try audio.start()
        } catch {
            input.removeTap(onBus: 0)
            return finish(with: .failed("glassmux couldn't start the microphone: \(error.localizedDescription)"))
        }
        self.audio = audio
        self.request = request
        task = Self.recognize(request, with: recognizer, agents: vocabulary) { [weak self] update in
            MainActor.assumeIsolated { self?.received(update, session: session) }
        }
    }

    private func received(_ update: Update, session: Int) {
        guard session == self.session, onEvent != nil else { return }
        switch update {
        case let .text(text, isFinal):
            latest = text
            if isFinal { finish(with: .final(text)) } else { onEvent?(.partial(text)) }
        case let .failed(message, noSpeech):
            if noSpeech || !latest.isEmpty {
                finish(with: .final(latest))
            } else {
                finish(with: .failed("Speech recognition stopped: \(message)"))
            }
        }
    }

    private func finish(with event: SpeechEvent) {
        let deliver = onEvent
        cancel()
        deliver?(event)
    }

    private func stopAudio() {
        guard let audio else { return }
        audio.stop()
        audio.inputNode.removeTap(onBus: 0)
        self.audio = nil
    }

    // MARK: - Off the main thread

    private enum Update: Sendable {
        case text(String, isFinal: Bool)
        case failed(String, noSpeech: Bool)
    }

    /// Microphone and speech permission; the callback gets nil when both are
    /// granted, or what to do about it, on the main actor.
    private nonisolated static func authorize(_ done: @escaping @MainActor (String?) -> Void) {
        let settings = "System Settings → Privacy & Security"
        AVCaptureDevice.requestAccess(for: .audio) { micAllowed in
            guard micAllowed else {
                Task { @MainActor in
                    done("glassmux can't use the microphone. Turn it on in \(settings) → Microphone, then try again.")
                }
                return
            }
            SFSpeechRecognizer.requestAuthorization { status in
                let problem: String? =
                    switch status {
                    case .authorized: nil
                    case .restricted: "Speech recognition is restricted on this Mac."
                    default:
                        "glassmux can't use speech recognition. Turn it on in \(settings) → Speech Recognition, then try again."
                    }
                Task { @MainActor in done(problem) }
            }
        }
    }

    /// Audio buffers arrive on a realtime thread; they go straight to the
    /// request, which is made for that.
    private nonisolated static func installTap(
        on input: AVAudioInputNode, feeding request: SFSpeechAudioBufferRecognitionRequest
    ) {
        nonisolated(unsafe) let request = request
        input.installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0)) { buffer, _ in
            request.append(buffer)
        }
    }

    private nonisolated static func recognize(
        _ request: SFSpeechAudioBufferRecognitionRequest, with recognizer: SFSpeechRecognizer, agents: [String],
        _ deliver: @escaping @Sendable (Update) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result {
                let transcription = result.bestTranscription
                // Timings are only reliable on the final result: a pause
                // after a name there can address the agent.
                let text =
                    result.isFinal
                    ? VoiceAddress.bestTranscript(
                        formatted: transcription.formattedString,
                        words: transcription.segments.map {
                            VoiceAddress.TimedWord($0.substring, start: $0.timestamp, duration: $0.duration)
                        }, agents: agents)
                    : transcription.formattedString
                let isFinal = result.isFinal
                DispatchQueue.main.async { deliver(.text(text, isFinal: isFinal)) }
            } else if let error {
                let ns = error as NSError
                // kAFAssistantErrorDomain 1110: nothing was said.
                let noSpeech = ns.code == 1110 || ns.code == 203
                let message = error.localizedDescription
                DispatchQueue.main.async { deliver(.failed(message, noSpeech: noSpeech)) }
            }
        }
    }
}
