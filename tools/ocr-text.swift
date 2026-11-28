// Prints the text Apple's Vision framework reads in each image, as JSON: {"path": ["line", …], …}.
// Used by check-store-assets.py --ocr. Run: swift tools/ocr-text.swift image.png …
import Foundation
import Vision

var out: [String: [String]] = [:]
for path in CommandLine.arguments.dropFirst() {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US", "de-DE"]
    request.usesLanguageCorrection = true
    let handler = VNImageRequestHandler(url: URL(fileURLWithPath: path))
    do {
        try handler.perform([request])
        out[path] = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    } catch {
        out[path] = []
        FileHandle.standardError.write(Data("can't read \(path): \(error)\n".utf8))
    }
}
let data = try JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
FileHandle.standardOutput.write(data)
