import AVFoundation
import Foundation
import Observation
import Speech
import DeckhandCore

/// Dictation that writes while you speak: Apple's on-device SpeechAnalyzer streams the words into the message field,
/// guesses are corrected as the sentence goes on, and it stops by itself after a pause. Nothing leaves the device.
@MainActor
@Observable
final class LiveDictation {
    static let shared = LiveDictation()

    private(set) var isListening = false
    /// What is final so far, and the current guess that may still change.
    private(set) var finalText = ""
    private(set) var volatileText = ""
    private(set) var level: Float = 0
    var text: String { DictationFixes.apply((finalText + volatileText).trimmingCharacters(in: .whitespaces)) }

    /// A pause this long after speech ends the dictation.
    static let pause: Duration = .seconds(1.6)

    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var results: Task<Void, Never>?
    private var lastVoice = ContinuousClock.now
    private var heardSpeech = false
    private var onFinish: ((String) -> Void)?

    /// Whether this device can dictate live in the user's language (the speech model may still need a download).
    static func isSupported(locale: Locale = .current) async -> Bool {
        guard SpeechTranscriber.isAvailable else { return false }
        return await SpeechTranscriber.supportedLocale(equivalentTo: locale) != nil
    }

    /// Starts listening; `partial` gets the text as it grows, `finished` the final text when it stops.
    func start(partial: @escaping (String) -> Void, finished: @escaping (String) -> Void) async throws {
        guard !isListening else { return }
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.microphone }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current) else { throw Failure.language }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        // The language's speech model, downloaded once by the system.
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Failure.audio }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.analyzer = analyzer; self.input = continuation
        finalText = ""; volatileText = ""; heardSpeech = false; lastVoice = .now
        onFinish = finished

        results = Task { [weak self] in
            do {
                for try await r in transcriber.results {
                    guard let self else { return }
                    let t = String(r.text.characters)
                    if r.isFinal { self.finalText += t; self.volatileText = "" } else { self.volatileText = t }
                    partial(self.text)
                }
            } catch {}
        }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .measurement, options: [.duckOthers, .allowBluetoothHFP])   // AirPods' microphone too
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        let engine = AVAudioEngine()
        let node = engine.inputNode
        let inFormat = node.outputFormat(forBus: 0)
        let converter = AVAudioConverter(from: inFormat, to: format)
        node.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            let rms = Self.rms(buffer)
            if let converter, let out = Self.convert(buffer, with: converter, to: format) { continuation.yield(AnalyzerInput(buffer: out)) }
            Task { @MainActor in self?.heard(rms) }
        }
        engine.prepare()
        try engine.start()
        self.engine = engine
        isListening = true
        try await analyzer.start(inputSequence: stream)
    }

    /// Ends listening and hands over the final text.
    func stop() async {
        guard isListening else { return }
        isListening = false
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop(); engine = nil
        input?.finish(); input = nil
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        analyzer = nil
        _ = await results?.value
        results = nil
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let done = text
        onFinish?(done); onFinish = nil
    }

    func cancel() async {
        onFinish = nil
        await stop()
        finalText = ""; volatileText = ""
    }

    /// Level meter and the pause that ends the dictation.
    private func heard(_ rms: Float) {
        level = min(1, rms * 12)
        if rms > 0.02 { heardSpeech = true; lastVoice = .now }
        else if heardSpeech, ContinuousClock.now - lastVoice > Self.pause, isListening { Task { await stop() } }
    }

    nonisolated static func rms(_ b: AVAudioPCMBuffer) -> Float {
        guard let d = b.floatChannelData?[0], b.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for i in 0..<Int(b.frameLength) { sum += d[i] * d[i] }
        return (sum / Float(b.frameLength)).squareRoot()
    }

    nonisolated static func convert(_ b: AVAudioPCMBuffer, with c: AVAudioConverter, to f: AVAudioFormat) -> AVAudioPCMBuffer? {
        let ratio = f.sampleRate / b.format.sampleRate
        guard let out = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * ratio + 32)) else { return nil }
        var fed = false
        var error: NSError?
        c.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return b
        }
        return error == nil ? out : nil
    }

    enum Failure: LocalizedError {
        case microphone, language, audio
        var errorDescription: String? {
            switch self {
            case .microphone: String(localized: "Allow microphone access for Deckhand in Settings.")
            case .language: String(localized: "Live dictation isn't available in this language on this device.")
            case .audio: String(localized: "The microphone couldn't be used for dictation.")
            }
        }
    }
}
