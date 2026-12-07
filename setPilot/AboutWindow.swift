import AppKit
import SwiftUI

/// setPilot's About window, in place of the standard panel, which can't be made taller: its icon,
/// name and version (with the commit where the build number goes), and any credits and copyright
/// the bundle has, as the standard panel shows them. Its width is fixed; its height can change,
/// the credits scrolling within it.
struct AboutWindow: View {
    static let id = "about"
    static let width: CGFloat = 280

    /// The icon, name and version (and copyright), and a few lines of any credits.
    static var minHeight: CGFloat { 160 + (copyright == nil ? 0 : 24) + (credits == nil ? 0 : 60) }

    /// Everything without scrolling, at the default text size: all of any credits.
    static var defaultHeight: CGFloat {
        guard let credits else { return minHeight }
        let text =
            NSAttributedString(string: credits.string,
                               attributes: [.font: NSFont.preferredFont(forTextStyle: .caption1)])
        let height = text.boundingRect(with: CGSize(width: width - 2 * creditsMargin,
                                                    height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        return minHeight - 60 + max(60, ceil(height) + 16)
    }

    /// Credits.rtf, .rtfd or .html in the app's resources, as the standard panel finds them.
    static let credits: NSAttributedString? = ["rtf", "rtfd", "html"].lazy
        .compactMap { Bundle.main.url(forResource: "Credits", withExtension: $0) }
        .compactMap { try? NSAttributedString(url: $0, options: [:], documentAttributes: nil) }
        .first

    static let copyright =
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String

    private static let creditsMargin: CGFloat = 20

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text(verbatim: "setPilot")
                .font(.title3.bold())
                .padding(.top, 10)
            Text("Version \(BuildInfo.summary)")
                .font(.caption)
                .textSelection(.enabled)
                .padding(.top, 4)
            if let credits = Self.credits,
               let text = try? AttributedString(credits, including: \.foundation) {
                ScrollView {
                    Text(text)
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, Self.creditsMargin)
                        .padding(.vertical, 8)
                }
                .padding(.top, 8)
            }
            if let copyright = Self.copyright {
                Text(copyright)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 20)
        .frame(width: Self.width)
        .frame(minHeight: Self.minHeight, maxHeight: .infinity, alignment: .top)
        // The standard panel's look: no title, the title bar the window's own colour.
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        // As the standard panel: never full screen or minimised.
        .windowFullScreenBehavior(.disabled)
        .windowMinimizeBehavior(.disabled)
    }
}

/// The app menu's About setPilot: opens the About window (or brings it forward), in front of
/// other apps' windows.
struct AboutButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("About setPilot") {
            openWindow(id: AboutWindow.id)
            NSApp.activate()
        }
    }
}
