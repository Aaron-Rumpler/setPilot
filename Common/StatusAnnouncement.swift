import SwiftUI

extension BulbReasons {
    /// What VoiceOver says when a status line changes to `status`, if anything. Not a moment's
    /// progress, which an outcome follows ("Connecting to the bulb…", "Syncing…"; a problem being
    /// tried again, "…; trying again…", is said), nor a routine answer the controls show already
    /// ("setPilot ok", "Bulb confirmed"), nor nothing.
    static func announcement(_ status: String) -> String? {
        let text = status.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if text.hasSuffix("…"), !text.contains(";"), !text.contains(":") { return nil }
        if routine(text) { return nil }
        return text
    }

    /// A routine answer: the change went (or the state was read), as the controls show.
    static func routine(_ status: String) -> Bool {
        status.hasSuffix(" ok") || ["Synced", "Bulb confirmed", "Switched on", "Switched off", "Up to date"].contains(status)
    }
}

extension View {
    /// Says a status line's changes to VoiceOver as they happen (otherwise it's only read when
    /// reached). The same text isn't said twice running: a status set again to it, or back to
    /// it after a moment's progress, isn't said again until something else is (or a routine
    /// answer comes between). `initial`: said as the view appears too (a line shown only while
    /// there's something to say).
    func announcesStatus(_ status: String, initial: Bool = false) -> some View {
        modifier(StatusAnnouncer(status: status, initial: initial))
    }
}

private struct StatusAnnouncer: ViewModifier {
    let status: String
    let initial: Bool
    @State private var said: String?

    func body(content: Content) -> some View {
        content.onChange(of: status, initial: initial) { _, new in
            if BulbReasons.routine(new.trimmingCharacters(in: .whitespaces)) {
                said = nil // it went: the same problem again later is news
                return
            }
            guard let text = BulbReasons.announcement(new), text != said else { return }
            said = text
            AccessibilityNotification.Announcement(AttributedString(text)).post()
        }
    }
}
