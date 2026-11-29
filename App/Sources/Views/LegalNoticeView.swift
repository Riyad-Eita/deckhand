import SwiftUI

/// Legal notice (Impressum, § 5 DDG) and the responsible person for the privacy policy (Art. 13 GDPR).
struct LegalNoticeView: View {
    static let name = "Riad Eita"
    static let address = ["Murtzaner Ring 55", "12681 Berlin", "Germany"]
    static let email = "riad.eita@icloud.com"
    static let privacyPolicy = URL(string: "https://github.com/Riyad-Eita/deckhand/blob/main/docs/privacy.md")!
    static let legalNotice = URL(string: "https://github.com/Riyad-Eita/deckhand/blob/main/docs/legal-notice.md")!

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.name).font(.body.weight(.semibold))
                    Text("Independent developer").font(.subheadline).foregroundStyle(.secondary)
                    ForEach(Self.address, id: \.self) { Text(String(localized: String.LocalizationValue($0))) }
                }
                .textSelection(.enabled)
                Link(destination: URL(string: "mailto:\(Self.email)")!) { Label(Self.email, systemImage: "envelope") }
            } header: { Text("Information according to § 5 DDG") }
            Section {
                Text("\(Self.name), address as above")
            } header: { Text("Responsible for the content (§ 18 (2) MStV)") }
            Section {
                Link(destination: Self.privacyPolicy) { Label("Privacy policy", systemImage: "hand.raised") }
                Link(destination: Self.legalNotice) { Label("Legal notice online", systemImage: "doc.text") }
            }
        }
        .navigationTitle("Legal notice")
        .navigationBarTitleDisplayMode(.inline)
    }
}
