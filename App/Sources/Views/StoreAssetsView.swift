import DeckhandCore
import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

/// Store images: a screenshot on a calm background with a short caption, at the exact size App Store Connect takes,
/// opaque (Apple refuses images with an alpha channel).
@MainActor
enum StoreImage {
    struct Palette: Identifiable, Hashable {
        let id: String
        let name: LocalizedStringKey
        let background: UIColor
        let text: UIColor
        static func == (a: Palette, b: Palette) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    static let palettes: [Palette] = [
        Palette(id: "paper", name: "Paper", background: UIColor(red: 0.957, green: 0.945, blue: 0.918, alpha: 1), text: UIColor(red: 0.114, green: 0.114, blue: 0.106, alpha: 1)),
        Palette(id: "ink", name: "Ink", background: UIColor(red: 0.086, green: 0.094, blue: 0.114, alpha: 1), text: UIColor(red: 0.949, green: 0.941, blue: 0.918, alpha: 1)),
        Palette(id: "sage", name: "Sage", background: UIColor(red: 0.867, green: 0.898, blue: 0.855, alpha: 1), text: UIColor(red: 0.122, green: 0.165, blue: 0.118, alpha: 1)),
        Palette(id: "clay", name: "Clay", background: UIColor(red: 0.918, green: 0.843, blue: 0.784, alpha: 1), text: UIColor(red: 0.169, green: 0.114, blue: 0.086, alpha: 1)),
    ]

    static func render(screenshot: UIImage, caption: String, canvas: StoreAssets.Canvas, palette: Palette) -> Data {
        let (w, h) = canvas.size
        let size = CGSize(width: w, height: h)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            palette.background.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let W = CGFloat(w), H = CGFloat(h)

            // Caption: up to two lines, centered, in the top band.
            let para = NSMutableParagraphStyle()
            para.alignment = .center
            para.lineBreakMode = .byWordWrapping
            let fontSize = W * (canvas == .iPad ? 0.052 : 0.075)
            let font = UIFont.systemFont(ofSize: fontSize, weight: .bold).withRounded()
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: palette.text, .paragraphStyle: para, .kern: -fontSize * 0.01]
            let box = CGRect(x: W * 0.08, y: H * 0.055, width: W * 0.84, height: fontSize * 2.6)
            let used = caption.isEmpty ? 0 : min(box.height, ceil((caption as NSString).boundingRect(
                with: box.size, options: [.usesLineFragmentOrigin], attributes: attrs, context: nil).height))
            (caption as NSString).draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs, context: nil)

            // The screenshot, scaled to fit below the caption, with rounded corners and a soft shadow.
            let top = box.minY + used + H * 0.04
            let maxW = W * (canvas == .iPad ? 0.84 : 0.80), maxH = H - top - H * 0.04
            let ratio = min(maxW / screenshot.size.width, maxH / screenshot.size.height)
            let shot = CGSize(width: screenshot.size.width * ratio, height: screenshot.size.height * ratio)
            let rect = CGRect(x: (W - shot.width) / 2, y: top, width: shot.width, height: shot.height)
            let radius = shot.width * (canvas == .iPad ? 0.035 : 0.09)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)
            let cg = ctx.cgContext
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: W * 0.012), blur: W * 0.04, color: UIColor.black.withAlphaComponent(0.22).cgColor)
            palette.background.setFill()
            path.fill()
            cg.restoreGState()
            cg.saveGState()
            path.addClip()
            screenshot.draw(in: rect)
            cg.restoreGState()
            palette.text.withAlphaComponent(0.12).setStroke()
            path.lineWidth = max(2, W * 0.002)
            path.stroke()
        }
        return opaquePNG(image) ?? Data()
    }

    /// PNG without an alpha channel (RGB): UIKit's pngData keeps one even for opaque images.
    static func opaquePNG(_ image: UIImage) -> Data? {
        guard let cg = image.cgImage,
              let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard let flat = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, flat, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

private extension UIFont {
    func withRounded() -> UIFont {
        guard let d = fontDescriptor.withDesign(.rounded) else { return self }
        return UIFont(descriptor: d, size: pointSize)
    }
}

/// Store images and texts from simulator screenshots.
struct StoreAssetsView: View {
    struct Source: Identifiable, Hashable {
        let id = UUID()
        let device: String
        let png: Data
    }

    let sources: [Source]
    @State private var captions: [UUID: String] = [:]
    @State private var palette = StoreImage.palettes[0]
    @State private var exporting: [URL]?
    @State private var busy = false
    @State private var app = ""
    @State private var about = ""
    @State private var chosen: Set<String> = ["en-US"]
    @State private var listings: [StoreAssets.Listing] = []
    @State private var writing = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Picker("Background", selection: $palette) {
                    ForEach(StoreImage.palettes) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                ForEach(sources) { s in
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Caption, e.g. Your forecast at a glance", text: Binding(get: { captions[s.id] ?? "" }, set: { captions[s.id] = String($0.prefix(StoreAssets.Limit.caption)) }))
                            .accessibilityIdentifier("store.caption.\(s.device)")
                        if let ui = UIImage(data: preview(s)) {
                            Image(uiImage: ui).resizable().scaledToFit().frame(maxHeight: 360)
                                .clipShape(RoundedRectangle(cornerRadius: 8)).frame(maxWidth: .infinity)
                        }
                        Text("\(StoreAssets.Canvas.forDevice(named: s.device).title) · \(s.device)").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Button {
                    Task { await export() }
                } label: {
                    HStack { Label("Save the images", systemImage: "square.and.arrow.down"); Spacer(); if busy { ProgressView() } }
                }
                .disabled(busy || sources.isEmpty)
                .accessibilityIdentifier("store.export")
            } header: { Text("Screenshots") } footer: {
                Text("A short caption that adds to the picture works best. Images come out at the size App Store Connect takes for the largest iPhone and iPad, without transparency.")
            }

            Section {
                TextField("App name", text: $app).accessibilityIdentifier("store.app")
                TextField("What it does, in a sentence or two", text: $about, axis: .vertical).lineLimit(2...5)
                    .accessibilityIdentifier("store.about")
                NavigationLink {
                    LanguagePicker(chosen: $chosen)
                } label: {
                    LabeledContent("Languages", value: "\(chosen.count)")
                }
                Button {
                    Task { await write() }
                } label: {
                    HStack { Label("Write the texts", systemImage: "text.badge.star"); Spacer(); if writing { ProgressView() } }
                }
                .disabled(writing || app.isEmpty || about.isEmpty || chosen.isEmpty || !AppSettings.shared.isConfigured)
                .accessibilityIdentifier("store.write")
                if let error { ProblemView(message: error, compact: true) }
            } header: { Text("Texts") } footer: {
                Text(AppSettings.shared.isConfigured ? "Your model writes name, subtitle, promotional text, description and keywords in each language, within Apple's limits. Read them before you use them."
                                                     : "Add your model key in Settings to write the texts.")
            }
            ForEach(listings) { l in
                Section {
                    field("Name", l.name, limit: StoreAssets.Limit.name)
                    field("Subtitle", l.subtitle, limit: StoreAssets.Limit.subtitle)
                    field("Promotional text", l.promotional, limit: StoreAssets.Limit.promotional)
                    field("Keywords", l.keywords, limit: StoreAssets.Limit.keywords)
                    field("Description", l.description, limit: StoreAssets.Limit.description)
                } header: { Text(StoreAssets.languages.first { $0.code == l.language }?.name ?? l.language) }
            }
        }
        .navigationTitle("Store images and texts")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } })) {
            if let exporting { ShareSheet(items: exporting) }
        }
        .onAppear { for s in sources where captions[s.id] == nil { captions[s.id] = "" } }
    }

    private func field(_ title: LocalizedStringKey, _ value: String, limit: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Text("\(value.count)/\(limit)").font(.caption2.monospacedDigit()).foregroundStyle(value.count > limit ? .red : .secondary)
                Button { UIPasteboard.general.string = value } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless).accessibilityLabel("Copy")
            }
            Text(value).textSelection(.enabled)
        }
    }

    private func preview(_ s: Source) -> Data {
        guard let shot = UIImage(data: s.png) else { return Data() }
        return StoreImage.render(screenshot: shot, caption: captions[s.id] ?? "", canvas: StoreAssets.Canvas.forDevice(named: s.device), palette: palette)
    }

    private func export() async {
        busy = true
        defer { busy = false }
        let dir = FileManager.default.temporaryDirectory.appending(path: "store-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var files: [URL] = []
        for (i, s) in sources.enumerated() {
            let canvas = StoreAssets.Canvas.forDevice(named: s.device)
            let url = dir.appending(path: StoreAssets.fileName(index: i, canvas: canvas, language: Locale.current.identifier.replacingOccurrences(of: "_", with: "-")))
            try? preview(s).write(to: url)
            files.append(url)
        }
        exporting = files
    }

    private func write() async {
        writing = true
        error = nil
        defer { writing = false }
        let codes = StoreAssets.languages.map(\.code).filter(chosen.contains)
        do {
            let reply = try await AppProviders.make(AppSettings.shared.providerConfig)
                .complete(system: StoreAssets.system, prompt: StoreAssets.prompt(app: app, about: about, languages: codes), maxTokens: 1_500 * codes.count)
            listings = StoreAssets.parse(reply, languages: codes)
            if listings.isEmpty { error = String(localized: "The model's answer had no texts in it. Try again.") }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct LanguagePicker: View {
    @Binding var chosen: Set<String>
    var body: some View {
        List(StoreAssets.languages, id: \.code) { l in
            Button {
                if chosen.contains(l.code) { chosen.remove(l.code) } else { chosen.insert(l.code) }
            } label: {
                HStack {
                    Text(LocalizedStringKey(l.name)).foregroundStyle(.primary)
                    Spacer()
                    if chosen.contains(l.code) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                }
            }
        }
        .navigationTitle("Languages")
        .navigationBarTitleDisplayMode(.inline)
    }
}
