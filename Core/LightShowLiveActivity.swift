#if os(iOS)
import ActivityKit
import Foundation

/// Keeps the light show's Live Activity in step with the player: started when a show plays,
/// updated at once on play, pause and seeking (`now`), on each new cue at most once a second,
/// and ended when the show stops, ends or is closed.
@MainActor
final class LightShowLiveActivity {
    static let shared = LightShowLiveActivity()
    private var activity: Activity<LightShowAttributes>?
    private var lastUpdate = Date.distantPast
    private var pendingUpdate: Task<Void, Never>?
    /// The system refused one (too many, say): not asked again at every change
    /// until the show stops.
    private var refused = false
    /// Why Play on the activity didn't start the show, until it plays.
    private var note: String?
    /// Without App Groups the widget extension, which draws it, isn't installed.
    #if WIZ_APP_GROUPS
    private static let drawn = true
    #else
    private static let drawn = false
    #endif

    /// One left from before (the app was quit or crashed during a show): end it.
    static func endLeftovers() {
        Task {
            for activity in Activity<LightShowAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// `now`: what the person did (play, pause, a seek), which goes at once; a new cue may wait
    /// for the next second.
    func changed(_ player: LightShowPlayer, now: Bool = false) {
        if player.isPlaying { note = nil }
        if activity == nil {
            guard Self.drawn, !refused, player.isPlaying,
                  ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let attributes = LightShowAttributes(title: player.mediaName ?? "Light Show",
                                                 show: player.show?.title ?? player.showName)
            let s = state(player)
            do {
                activity = try Activity.request(
                    attributes: attributes,
                    content: ActivityContent(state: s, staleDate: Self.stale(s)))
            } catch {
                refused = true
                return
            }
            lastUpdate = .now
            LightShowControl.handler = { [weak player] action in
                switch action {
                case .toggle: player?.togglePlayFromOutside()
                case .stop: player?.stop()
                }
            }
            return
        }
        // Live Activities have an update budget: a burst of cues comes as one update.
        pendingUpdate?.cancel()
        let wait = now ? 0 : max(0, 1 - Date.now.timeIntervalSince(lastUpdate))
        pendingUpdate = Task { [weak self, weak player] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard !Task.isCancelled, let self, let player,
                  let activity = self.activity else { return }
            self.lastUpdate = .now
            let s = self.state(player)
            await activity.update(ActivityContent(state: s, staleDate: Self.stale(s)))
        }
    }

    /// Play on the activity was refused: the show is to be asked about first, which only the app
    /// can do. Said on the activity, where Play was pressed.
    func needsTheApp(_ player: LightShowPlayer) {
        note = "Open setPilot to play it: it asks first"
        changed(player, now: true)
    }

    func end() {
        pendingUpdate?.cancel()
        LightShowControl.handler = nil
        refused = false
        note = nil
        guard let activity else { return }
        self.activity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    /// Out of date once the media would have ended, so one the app couldn't end (it was killed)
    /// doesn't claim to be playing for hours. Paused, or playing before its length is known:
    /// a while (a pause can be long; the app ends it when the show's stopped or closed).
    private static func stale(_ s: LightShowAttributes.ContentState) -> Date {
        if s.playing, s.duration > 0 { return s.start.addingTimeInterval(s.duration + 60) }
        return .now.addingTimeInterval(s.playing ? 15 * 60 : 4 * 3600)
    }

    private func state(_ player: LightShowPlayer) -> LightShowAttributes.ContentState {
        let cue = player.currentCue.flatMap { i in
            player.show.map { $0.cues.indices.contains(i) ? $0.cues[i] : nil } ?? nil
        }
        return .init(playing: player.isPlaying, position: player.time, at: .now,
                     duration: player.duration,
                     cue: cue?.label, swatch: player.swatch, note: note)
    }
}
#endif
