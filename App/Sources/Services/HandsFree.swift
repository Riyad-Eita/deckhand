import AVFoundation
import DeckhandCore
import Foundation
import Observation

/// Hands-free: replies are read aloud, approvals are asked out loud and answered by voice ("allow", "deny", "stop"),
/// and after a reply the next request can simply be spoken. Works through AirPods and other Bluetooth headsets.
@MainActor
@Observable
final class HandsFree: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = HandsFree()

    var enabled: Bool = UserDefaults.standard.bool(forKey: "handsFree.enabled") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "handsFree.enabled")
            if !enabled { stopAll() }
        }
    }
    private(set) var isSpeaking = false
    private(set) var isListening = false

    private let synthesizer = AVSpeechSynthesizer()
    private var afterSpeech: (() -> Void)?
    private var listenTask: Task<Void, Never>?
    private var quietSpeech: Task<Void, Never>?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Reads `text` aloud (Markdown and code left out), then runs `then`.
    func speak(_ markdown: String, then: (() -> Void)? = nil) {
        let text = SpokenText.from(markdown, codeNote: String(localized: "There is code on the screen."))
        guard !text.isEmpty else { then?(); return }
        stopSpeaking()
        afterSpeech = then
        isSpeaking = true
        if Quiet.isOn { pretendToSpeak(text); return }
        configureAudio()
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: Locale.preferredLanguages.first ?? "en-US")
        u.prefersAssistiveTechnologySettings = true
        synthesizer.speak(u)
    }

    /// Test runs never touch the speaker: the speech "lasts" about as long as it would, then finishes as usual.
    private func pretendToSpeak(_ text: String) {
        let seconds = min(4, 0.5 + Double(text.count) * 0.02)
        quietSpeech = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.isSpeaking else { return }
            self.finishSpeaking()
        }
    }

    private func finishSpeaking() {
        isSpeaking = false
        let next = afterSpeech
        afterSpeech = nil
        if !Quiet.isOn { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        next?()
    }

    func stopSpeaking() {
        afterSpeech = nil
        quietSpeech?.cancel(); quietSpeech = nil
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        isSpeaking = false
    }

    func stopAll() {
        stopSpeaking()
        listenTask?.cancel(); listenTask = nil
        if isListening { Task { await LiveDictation.shared.cancel() } }
        isListening = false
    }

    /// Asks about an approval out loud and listens for the answer. Steps that can do damage, or break a house rule,
    /// are only said: they need a tap on the screen.
    func ask(_ approval: ChatModel.PendingApproval, stop: @escaping () -> Void) {
        let what = Self.describe(approval.call)
        if approval.danger != nil || approval.rule != nil {
            speak(String(localized: "Approval needed: \(what). This one can do damage, so it needs a tap on the screen."))
            return
        }
        speak(String(localized: "Approval needed: \(what). Say allow, deny or stop.")) { [weak self] in
            self?.listenForCommand(attempts: 3) { command in
                switch command {
                case .allow: approval.respond(.allow)
                case .deny: approval.respond(.deny(reason: nil))
                case .stop: stop()
                }
            }
        }
    }

    /// After a reply: listens for the next request ("stop" ends hands-free).
    func listenForRequest(send: @escaping (String) -> Void) {
        listen { [weak self] text in
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            if VoiceCommand.parse(t) == .stop { self?.enabled = false; return }
            send(t)
        }
    }

    private func listenForCommand(attempts: Int, _ handle: @escaping (VoiceCommand) -> Void) {
        guard attempts > 0 else { return }
        listen(partial: { VoiceCommand.parse($0) != nil }) { [weak self] text in
            if let c = VoiceCommand.parse(text) { handle(c) } else { self?.listenForCommand(attempts: attempts - 1, handle) }
        }
    }

    /// One dictation; `partial` returning true ends it early (a command was heard).
    private func listen(partial: ((String) -> Bool)? = nil, finished: @escaping (String) -> Void) {
        guard enabled else { return }
        listenTask?.cancel()
        listenTask = Task { [weak self] in
            guard await LiveDictation.isSupported() else { return }
            self?.isListening = true
            do {
                try await LiveDictation.shared.start(partial: { text in
                    if partial?(text) == true { Task { await LiveDictation.shared.stop() } }
                }, finished: { text in
                    self?.isListening = false
                    finished(text)
                })
            } catch {
                self?.isListening = false
            }
        }
    }

    /// Speaking through AirPods and other headsets, ducking other audio.
    private func configureAudio() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP, .allowBluetoothA2DP, .defaultToSpeaker, .duckOthers])
        try? s.setActive(true)
    }

    static func describe(_ call: ToolCall) -> String {
        switch call.name {
        case "run_command":
            let c = call.input["command"]?.stringValue ?? ""
            return String(localized: "run \(c.count > 80 ? String(c.prefix(80)) : c)")
        case "write_file", "edit_file":
            return String(localized: "change \(call.input["path"]?.stringValue ?? "a file")")
        default:
            return call.name.replacingOccurrences(of: "_", with: " ")
        }
    }

    // MARK: AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finishSpeaking() }
    }
}
