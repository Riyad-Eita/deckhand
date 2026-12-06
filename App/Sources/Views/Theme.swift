import DeckhandCore
import SwiftUI

/// Deckhand's design system: graphite and paper, one blue accent, monospaced detail, brand marks for integrations.
enum Theme {
    static let accent = Color.accentColor
    static let mono = Font.system(.footnote, design: .monospaced)
    static let monoSmall = Font.system(.caption, design: .monospaced)
    static let corner: CGFloat = 14

    /// Card surface that sits on grouped backgrounds in light and dark mode.
    static let card = Color(uiColor: .secondarySystemGroupedBackground)
    static let hairline = Color.primary.opacity(0.08)
    /// The prompt bubble keeps one deep brand blue in both modes: white text on it passes 4.5:1, which the lighter
    /// dark-mode accent does not. Queued prompts use a calm slate instead of fading the bubble, for the same reason.
    static let userBubble = dynamic(light: 0x3566E0, dark: 0x3566E0)
    static let userBubbleDimmed = dynamic(light: 0x5A6FA8, dark: 0x5A6FA8)
    static let codeBackground = Color.primary.opacity(0.05)

    /// Status colors for text, badges and small marks: a darker shade in light mode and a lighter one in dark mode,
    /// so small text keeps 4.5:1 contrast on cards, grouped backgrounds and its own tinted capsule.
    static let ok = dynamic(light: 0x1B7430, dark: 0x30D158)
    static let warn = dynamic(light: 0xA04B00, dark: 0xFF9F0A)
    static let bad = dynamic(light: 0xC0271D, dark: 0xFF6961)

    private static func dynamic(light: Int, dark: Int) -> Color {
        func rgb(_ v: Int) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
        }
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }

    static func statusColor(_ state: Connections.State) -> Color {
        switch state {
        case .connected: .green
        case .connecting: .orange
        case .failed: .red
        case .idle: .secondary.opacity(0.4)
        }
    }
}

/// Side by side, and one under the other at the accessibility text sizes, where side by side squeezes words into
/// broken lines ("4:20 P / M", "Build- / ing").
struct AdaptiveStack<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var spacing: CGFloat?
    @ViewBuilder var content: Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: spacing))
        layout { content }
            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
    }
}

struct StatusDot: View {
    let state: Connections.State
    var body: some View {
        Circle()
            .fill(Theme.statusColor(state))
            .frame(width: 8, height: 8)
            .overlay {
                if state == .connected {
                    Circle().stroke(Color.green.opacity(0.35), lineWidth: 4).blur(radius: 1)
                }
            }
            .accessibilityLabel(label)
    }

    private var label: String {
        switch state {
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .failed: "Connection failed"
        case .idle: "Not connected"
        }
    }
}

/// Logos of the services Deckhand works with, used to show compatibility.
enum Brand: String, CaseIterable {
    case claude, anthropic, openai, codex, github, openrouter, mcp, ollama, gemini, mistral, opencode, antigravity, aider

    var asset: String { "brand-\(rawValue)" }
    /// Brands shown with a plain symbol instead of artwork.
    var symbol: String? {
        switch self {
        case .opencode: "chevron.left.forwardslash.chevron.right"
        case .antigravity: "arrow.up.circle"
        case .aider: "text.bubble"
        default: nil
        }
    }

    var tint: Color {
        switch self {
        case .claude: Color(red: 0.851, green: 0.467, blue: 0.341) // Claude's coral
        case .gemini: Color(red: 0.557, green: 0.459, blue: 0.698)
        case .openrouter: Color(red: 0.396, green: 0.400, blue: 0.945)
        case .mistral: Color(red: 0.98, green: 0.45, blue: 0.13)
        default: .primary
        }
    }

    static func forProvider(_ kind: ProviderKind) -> Brand? {
        switch kind {
        case .anthropic: .claude
        case .openAI: .openai
        case .openRouter: .openrouter
        case .gemini: .gemini
        case .mistral: .mistral
        case .custom: nil
        }
    }
}

/// A brand mark in a soft rounded tile.
struct BrandIcon: View {
    let brand: Brand?
    var fallback: String = "key.horizontal"
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Theme.card)
                .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).stroke(Theme.hairline))
            if let brand, let symbol = brand.symbol {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.4, weight: .semibold))
                    .foregroundStyle(brand.tint)
            } else if let brand {
                Image(brand.asset)
                    .resizable()
                    .renderingMode(.template)
                    .scaledToFit()
                    .foregroundStyle(brand.tint)
                    .padding(size * 0.2)
            } else {
                Image(systemName: fallback)
                    .font(.system(size: size * 0.42, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension Engine {
    @MainActor var brand: Brand? {
        switch self {
        case .ownKey: Brand.forProvider(AppSettings.shared.providerKind)
        case .codex: .codex
        case .claudeCode: .claude
        case .gemini: .gemini
        case .opencode: .opencode
        case .antigravity: .antigravity
        case .aider: .aider
        }
    }

    var shortTitle: String {
        switch self {
        case .ownKey: String(localized: "Your key")
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        case .gemini: "Gemini CLI"
        case .opencode: "OpenCode"
        case .antigravity: "Antigravity"
        case .aider: "Aider"
        }
    }
}

extension ServerCLI {
    /// The order the agents are offered in.
    static let displayOrder: [ServerCLI] = [.claudeCode, .codex, .antigravity, .gemini, .opencode, .aider]

    /// Whether the CLI reports how much of a plan is left (Gemini CLI and OpenCode run on keys, without one).
    var reportsPlanUsage: Bool { self == .claudeCode || self == .codex }

    var brand: Brand {
        switch self {
        case .codex: .codex
        case .claudeCode: .claude
        case .gemini: .gemini
        case .opencode: .opencode
        case .antigravity: .antigravity
        case .aider: .aider
        }
    }
}

/// Row content for tappable list rows: primary title, secondary subtitle, never tinted.
struct RowLabel<Icon: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        HStack(spacing: 12) {
            icon()
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
