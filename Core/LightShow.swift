import AVFoundation
import Foundation
#if os(iOS)
import UIKit
#endif

/// A light show file: setPilot states to send at times in a piece of media. See docs/LIGHT-SHOW.md.
struct LightShow {
    struct Cue: Identifiable {
        /// Its place in the sorted list.
        let id: Int
        /// Media time, in seconds.
        let time: Double
        /// setPilot params, sent as they are.
        let pilot: [String: Any]
        let label: String?

        /// The params as one line of JSON, for the cue list.
        var summary: String { JSONText.compact(pilot) }
    }

    let title: String?
    let media: String?
    let cues: [Cue]
    /// Things in the file that will probably misbehave on the bulb (it's still playable).
    let warnings: [String]

    // Worked out once, from the cues alone: the player asks for these each time its view is
    // drawn, many times a second while playing.

    /// A cue starts something whose flashing can't be judged at any speed: one of the bulb's
    /// stored scenes, another ID that isn't built in sent without an elm object (whatever the
    /// bulb keeps under it), or an elm that isn't an object. (An inline scene's, at the speed the
    /// show is judged at: `cantBeJudged(bulbSpeed:)`.)
    private let unjudgedCue: Bool
    /// Every speed the show cues (as judged: Flashing.judgedSpeed). Any may change the speed of
    /// whatever the bulb was playing before the show, not only those before its first light of
    /// its own: the bulb refuses some cues (all channels at 0, an elm without a sceneId), and
    /// keeps playing what it was.
    let speeds: [Int]
    /// The inline scenes the cues start (a stored scene plays instead of any elm with it).
    private let inlineScenes: [[String: Any]]
    /// More than 3 cues in some second.
    private let cuesFlash: Bool

    init(title: String?, media: String?, cues: [Cue]) {
        self.title = title
        self.media = media
        self.cues = cues
        warnings = Self.warnings(cues)
        unjudgedCue = cues.contains { cue in
            if let id = (cue.pilot["sceneId"] as? NSNumber)?.intValue {
                if Scenes.isStoredSlot(id) { return true }
                if !Scenes.isBuiltIn(id), !(cue.pilot["elm"] is [String: Any]) { return true }
            }
            guard let elm = cue.pilot["elm"] else { return false }
            return !(elm is [String: Any])
        }
        speeds = cues.compactMap { Flashing.judgedSpeed($0.pilot["speed"]) }
        inlineScenes = cues.compactMap { cue in
            if let id = (cue.pilot["sceneId"] as? NSNumber)?.intValue, Scenes.isStoredSlot(id) {
                return nil
            }
            return cue.pilot["elm"] as? [String: Any]
        }
        var start = 0
        var many = false
        for end in cues.indices {
            // (Within a second and a little: cues go out on a 10 ms tick, and the delay can move.)
            while cues[end].time - cues[start].time >= 1.02 { start += 1 }
            if end - start + 1 > 3 { many = true; break }
        }
        cuesFlash = many
    }

    struct ParseError: Error { let message: String }

    static func parse(_ data: Data) -> Result<LightShow, ParseError> {
        guard let obj = Net.json(data) else {
            return .failure(ParseError(message: "Not a JSON object"))
        }
        // Exactly 1: not true (an NSNumber too, told apart as in `seconds`), and not 1.5.
        guard let format = obj["setPilotLightShow"] as? NSNumber,
              CFGetTypeID(format) != CFBooleanGetTypeID(),
              format.doubleValue == 1 else {
            return .failure(ParseError(
                message: "Not a setPilot light show (no \"setPilotLightShow\": 1)"))
        }
        guard let list = obj["cues"] as? [Any] else {
            return .failure(ParseError(message: "No \"cues\" list"))
        }
        var raw: [(time: Double, pilot: [String: Any], label: String?)] = []
        for (i, item) in list.enumerated() {
            guard let cue = item as? [String: Any] else {
                return .failure(ParseError(message: "Cue \(i + 1) isn't an object"))
            }
            guard let time = cue["t"].flatMap(Self.seconds), time >= 0 else {
                return .failure(ParseError(
                    message: "Cue \(i + 1) has no valid \"t\" (seconds, or \"m:ss.sss\")"))
            }
            guard let pilot = cue["pilot"] as? [String: Any], !pilot.isEmpty else {
                return .failure(ParseError(message: "Cue \(i + 1) has no \"pilot\" params"))
            }
            raw.append((time, pilot, cue["label"] as? String))
        }
        // Stable, so cues at the same time keep the file's order.
        let sorted = raw.enumerated()
            .sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
        let cues = sorted.enumerated().map {
            Cue(id: $0.offset, time: $0.element.time, pilot: $0.element.pilot,
                label: $0.element.label)
        }
        return .success(LightShow(title: obj["title"] as? String, media: obj["media"] as? String,
                                  cues: cues))
    }

    /// Seconds from a number, or from "m:ss.sss" / "h:mm:ss.sss". Only times that can be: 0 or
    /// more, and finite and within reason (Double parses "inf", and JSON allows 1e300).
    static func seconds(_ value: Any) -> Double? {
        func valid(_ t: Double) -> Double? { t >= 0 && t < 10_000_000 ? t : nil } // NaN fails too
        // JSON true/false are NSNumbers too, but `is Bool` can't tell them apart: it holds for any
        // NSNumber that's 0 or 1 (so "t": 0 would be refused). CF's boolean type can.
        if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() {
            return valid(n.doubleValue)
        }
        guard let s = value as? String else { return nil }
        let parts = s.trimmingCharacters(in: .whitespaces).split(separator: ":",
                                                                 omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (i, part) in parts.enumerated() {
            // Plain numbers only ("1e3" and "inf" are Doubles too); minutes and hours whole, and
            // seconds and minutes after the first part under 60 ("1:75" is a typo, not 2:15).
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }),
                  let v = Double(part), v >= 0 else { return nil }
            if i < parts.count - 1, v != v.rounded() { return nil }
            if i > 0, v >= 60 { return nil }
            total = total * 60 + v
        }
        return valid(total)
    }

    /// More than 3 changes of the light in some second (Flashing), or a cue that starts an
    /// inline scene that flashes itself, at the fastest speed it may play at, or one that can't
    /// be judged (`cantBeJudged(bulbSpeed:)`).
    var flashes: Bool { flashes(bulbSpeed: 100) }

    /// The same, with the bulb on `bulbSpeed` before the show: the bulb keeps a speed it's given,
    /// so an inline scene may play at any speed the show sets (seeking back, or played again
    /// without putting the light back), or at the one it started on.
    func flashes(bulbSpeed: Int) -> Bool {
        cantBeJudged(bulbSpeed: bulbSpeed) || flashesAsJudged(bulbSpeed: bulbSpeed)
    }

    /// The fastest speed an inline scene of the show may play at (see `flashes(bulbSpeed:)`).
    private func fastestSpeed(bulbSpeed: Int) -> Int { max(100, bulbSpeed, speeds.max() ?? 100) }

    /// Whether a cue starts something whose flashing can't be judged: `unjudgedCue`, or an inline
    /// scene with a field other than the bulb's default that a light may play in ways the steps
    /// don't show (Flashing.canJudge), unless its modifier is known to be fast at the fastest
    /// speed it may play at (Flashing.judged), as everywhere else.
    func cantBeJudged(bulbSpeed: Int) -> Bool {
        let fastest = fastestSpeed(bulbSpeed: bulbSpeed)
        return unjudgedCue || inlineScenes.contains { !Flashing.judged(elm: $0, speed: fastest) }
    }

    /// Whether it flashes by what can be judged (the cues' timing, and inline scenes that can be
    /// read, or are known to be fast, at the fastest speed they may play at).
    func flashesAsJudged(bulbSpeed: Int) -> Bool {
        if cuesFlash { return true }
        let fastest = fastestSpeed(bulbSpeed: bulbSpeed)
        return inlineScenes.contains {
            Flashing.judged(elm: $0, speed: fastest) && Flashing.flashes(elm: $0, speed: fastest)
        }
    }

    private static func warnings(_ cues: [Cue]) -> [String] {
        var out: [String] = []
        let close = zip(cues, cues.dropFirst()).filter { $1.time - $0.time < 0.08 }.count
        if close > 0 { out.append("\(close) cue\(close == 1 ? " comes" : "s come") less than 80 ms after the one before: the bulb may drop some") }
        let channels = ["r", "g", "b", "c", "w"]
        // By the light each cue leaves (channels it leaves out are kept), so {"w": 0} after a cue
        // with only w on counts too.
        var dark: [Cue] = []
        var light: [String: Any] = [:]
        for cue in cues {
            light = state(after: CollectionOfOne(cue), from: light)
            let touchesChannels = channels.contains { cue.pilot[$0] != nil }
            if touchesChannels, channels.allSatisfy({ (light[$0] as? NSNumber)?.intValue == 0 }) {
                dark.append(cue)
            }
        }
        if let first = dark.first {
            out.append("\(dark.count) cue\(dark.count == 1 ? " sets" : "s set") every channel to 0 (first at \(LightShowPlayer.format(first.time))), which the bulb refuses")
        }
        return out
    }

    /// The state the show is in after these cues: a colour replaces the previous colour (and its
    /// scene speed), everything else accumulates. Fades are dropped, to jump straight there.
    /// `start`: the state before them (for working through cues one at a time).
    static func state(after cues: some Sequence<Cue>,
                      from start: [String: Any] = [:]) -> [String: Any] {
        let channels: Set<String> = ["r", "g", "b", "c", "w"]
        let otherColour: Set<String> = ["temp", "sceneId", "elm", "speed"]
        var state = start
        for cue in cues {
            if cue.pilot["temp"] != nil || cue.pilot["sceneId"] != nil {
                // A temperature or scene replaces the colour altogether.
                state = state.filter { !channels.contains($0.key) && !otherColour.contains($0.key) }
            } else if cue.pilot.keys.contains(where: channels.contains) {
                // Channels: a temperature or scene goes, but the channels not sent stay as they
                // were (the bulb keeps them), as when the cues are played one by one.
                state = state.filter { !otherColour.contains($0.key) }
            }
            // A setPilot without "state" switches the bulb on: an earlier off no longer holds. Not
            // a speed on its own, though: the player holds that while the bulb is off.
            if cue.pilot["state"] == nil,
               cue.pilot.keys.contains(where: { $0 != "trans" && $0 != "speed" }) {
                state["state"] = nil
            }
            state.merge(cue.pilot) { $1 }
        }
        state["trans"] = nil
        return state
    }
}

/// Plays media and sends the bulb the light show's cues as it goes, each `delay` early.
@MainActor @Observable
final class LightShowPlayer {
    let model: Model
    let player = AVPlayer()

    private(set) var mediaName: String?
    private(set) var hasVideo = false
    private(set) var duration = 0.0
    private(set) var show: LightShow?
    private(set) var showName: String?
    /// Why the media can't be played, and why the last show file couldn't be opened: kept apart,
    /// so opening one doesn't wipe what's still true of the other.
    private(set) var mediaError: String?
    private(set) var showError: String?
    /// Why Play didn't start the show (another was opened while it was asked about), until Play
    /// is pressed again or another show is opened.
    var playNote: String?
    /// What's wrong, if anything: all of it, if more than one thing is.
    var error: String? {
        let all = [mediaError, showError, playNote].compactMap { $0 }
        return all.isEmpty ? nil : all.joined(separator: "; ")
    }
    /// Counts shows opened: a question about one isn't the answer for another opened meanwhile.
    @ObservationIgnored private(set) var opened = 0
    /// Why the light wasn't wholly put back after the last show, until the next one starts.
    private(set) var restoreNote: String?

    /// The media time, for the transport (updated as it plays).
    private(set) var time = 0.0
    private(set) var isPlaying = false {
        didSet {
            #if os(iOS)
            // Video keeps the screen on by itself; audio doesn't. A show carries on with the phone
            // locked or in another app (the audio background mode; a video's picture is taken off
            // the screen meanwhile, PlayerView), with the Live Activity on the Lock Screen. Kept
            // awake anyway, so the picture's still there to watch.
            if isPlaying != oldValue {
                UIApplication.shared.isIdleTimerDisabled = isPlaying
                LightShowLiveActivity.shared.changed(self, now: true)
            }
            #endif
        }
    }
    /// The cue sent most recently, for the cue list.
    private(set) var currentCue: Int? {
        didSet {
            #if os(iOS)
            if currentCue != oldValue, isPlaying { LightShowLiveActivity.shared.changed(self) }
            #endif
        }
    }
    /// The show's state as last sent, for the on-screen swatch.
    private(set) var light: [String: Any] = [:]

    /// How early cues are sent, in ms (negative: late). Remembered.
    var delay: Double = (UserDefaults.standard.object(forKey: LightShowPlayer.delayKey) as? Double)
        .flatMap { $0.isFinite ? LightShowPlayer.delayRange.clamp($0) : nil } ?? 200 {
        didSet {
            UserDefaults.standard.set(delay, forKey: Self.delayKey)
            // Nothing goes while it's being changed; then the state at the new point, once.
            if delay != oldValue {
                delayChanged = .now
                sentUpTo = nil
            }
            if !isPlaying { showPosition(at: time) } // the highlight and stage follow while paused
        }
    }
    static let delayKey = "lightShowDelay"
    /// What the delay can be set to, in ms (the slider's range too).
    static let delayRange: ClosedRange<Double> = -500...1500
    /// Off: play the show on screen only.
    var sendsToBulb = UserDefaults.standard.object(forKey: LightShowPlayer.sendKey) as? Bool
                      ?? true {
        didSet {
            UserDefaults.standard.set(sendsToBulb, forKey: Self.sendKey)
            // Turned on part way: bring the bulb to where the show is, not just the cues to come.
            if sendsToBulb, !oldValue { sentUpTo = nil }
        }
    }
    static let sendKey = "lightShowSends"
    /// Put the light back as it was before the show, when it's stopped or ends.
    var restores = UserDefaults.standard.object(forKey: LightShowPlayer.restoreKey) as? Bool
                   ?? true {
        didSet { UserDefaults.standard.set(restores, forKey: Self.restoreKey) }
    }
    static let restoreKey = "lightShowRestores"

    /// The show time cues have been sent up to; nil until playback starts (or after a jump is due).
    @ObservationIgnored private var sentUpTo: Double?
    @ObservationIgnored private var nextCue = 0
    @ObservationIgnored private var saved: Model.SavedLight?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var mediaAccess: URL?
    /// The media and show open in this player, for Handoff (the remembered ones sync, so they
    /// can be another device's).
    @ObservationIgnored private(set) var mediaURL: URL?
    @ObservationIgnored private(set) var showURL: URL?
    @ObservationIgnored private var scrubbing = false
    /// A seek is under way: the player's time is still the old one until it finishes.
    @ObservationIgnored private var seeking = false
    @ObservationIgnored private var seekGeneration = 0
    /// How close to its time a cue counts as due: a seek lands on the nearest 1/600 s (often just
    /// before the time asked for), and adding the delay back can come out a hair short, so a cue
    /// tapped in the list would otherwise not be the current one when the media gets there.
    static let slack = 0.002
    /// A scene's speed still to be sent. Speed only takes in a setPilot of its own, so it goes
    /// 300 ms after the scene's (`speedTask`), and only while the bulb is on: on its own it would
    /// switch the bulb on. So while the show has the bulb off it waits for a cue that switches it
    /// back on. A new colour, scene or speed makes it out of date; a dimming or fade change, or
    /// switching off, doesn't.
    @ObservationIgnored private var pendingSpeed: Any?
    @ObservationIgnored private var speedTask: Task<Void, Never>?
    /// A seek made without a completion handler (the item wasn't ready): where to, and when.
    @ObservationIgnored private var plainSeek: (to: Double, at: Date)?
    /// The delay slider is being dragged.
    @ObservationIgnored private var delayDragging = false
    /// When the delay was last changed.
    @ObservationIgnored private var delayChanged = Date.distantPast
    /// How long the delay stays put before cues go again (a stepper or key held down changes it
    /// several times a second).
    static let delaySettle = 0.4
    @ObservationIgnored private var settingsObserver: NSObjectProtocol?

    /// The one on screen, for Handoff (there's one at a time). Held by HandoffRouter, where
    /// SwiftUI sees it change.
    static var current: LightShowPlayer? {
        get { HandoffRouter.shared.lightShowPlayer }
        set { HandoffRouter.shared.lightShowPlayer = newValue }
    }

    init(model: Model) {
        self.model = model
        Self.current = self
        startTicking()
        // These two sync through iCloud (CloudSync).
        settingsObserver =
            NotificationCenter.default.addObserver(forName: CloudSync.settingsChanged, object: nil,
                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let defaults = UserDefaults.standard
                let sends = defaults.object(forKey: Self.sendKey) as? Bool ?? true
                if sends != self.sendsToBulb { self.sendsToBulb = sends }
                let restores = defaults.object(forKey: Self.restoreKey) as? Bool ?? true
                if restores != self.restores { self.restores = restores }
            }
        }
    }

    // MARK: Files

    func openMedia(_ url: URL) {
        stop()
        mediaAccess?.stopAccessingSecurityScopedResource()
        mediaAccess = url.startAccessingSecurityScopedResource() ? url : nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        #endif
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }
        player.replaceCurrentItem(with: item)
        seekGeneration += 1 // a seek still landing was in the old item
        seeking = false
        plainSeek = nil
        mediaName = url.lastPathComponent
        mediaURL = url
        LastShow.remember(media: url)
        hasVideo = false
        duration = 0
        time = 0
        mediaError = nil
        showPosition(at: 0) // a cue at the very start is highlighted from the start, not from Play
        let name = url.lastPathComponent
        Task {
            do {
                let (playable, length) = try await asset.load(.isPlayable, .duration)
                let video = try await asset.loadTracks(withMediaType: .video)
                guard player.currentItem === item else { return }
                if !playable { mediaError = "“\(name)” can't be played" }
                hasVideo = !video.isEmpty
                let seconds = CMTimeGetSeconds(length)
                duration = seconds.isFinite ? seconds : 0
                #if os(iOS)
                LightShowLiveActivity.shared.changed(self) // its progress, now the length's known
                #endif
            } catch {
                guard player.currentItem === item else { return }
                // (The system's text ends in a full stop, which the status line doesn't have.)
                var why = error.localizedDescription
                while why.hasSuffix(".") || why.hasSuffix(" ") { why.removeLast() }
                mediaError = "Couldn't open “\(name)”: \(why)"
            }
        }
    }

    func openShow(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            showError = "Couldn't read “\(url.lastPathComponent)”"
            return
        }
        switch LightShow.parse(data) {
        case .success(let s):
            // Only once it's opened: a file that fails leaves the open show as it was.
            opened += 1
            restoreNote = nil // about the last show
            playNote = nil
            #if os(iOS)
            // it names the show: the next play starts one for this
            LightShowLiveActivity.shared.end()
            #endif
            show = s
            confirmed = false // this show's flashing hasn't been asked about
            // A flashing one opened while playing: paused, for Play to ask first.
            if showFlashes, Flashing.asks, player.rate != 0 {
                player.pause()
                restoreNote = flashingNote
            }
            showName = url.lastPathComponent
            showURL = url
            LastShow.remember(show: url)
            showError = nil
            sentUpTo = nil // catch up to wherever the media is, on the next tick that plays
            pendingSpeed = nil // the old show's
            speedTask?.cancel()
            speedTask = nil
            nextCue = 0
            showPosition(at: time)
        case .failure(let e):
            showError = "“\(url.lastPathComponent)”: \(e.message)"
        }
    }

    // MARK: Transport

    func togglePlay() { isPlaying ? pause() : play() }

    static let flashingNotes = [
        "This show flashes quickly: press Play to start it, so you're asked first",
        "setPilot can't tell how fast this show changes the light: press Play to start it, so you're asked first",
    ]
    /// The note asking for Play, for the open show.
    var flashingNote: String { Self.flashingNotes[showFlashesUnknown ? 1 : 0] }

    /// Whether the open show flashes, at the speed the bulb may play its scenes at, or makes the
    /// scene playing before it flash (or may: one that can't be judged).
    var showFlashes: Bool {
        guard let show else { return false }
        let before = playingBefore
        return show.flashes(bulbSpeed: model.flashingSpeed) || before.flashes || before.unknown
    }

    /// Whether it may, by what can't be judged only (a stored scene it cues, say, or the scene
    /// playing before it): asked about and warned of as "may flash".
    var showFlashesUnknown: Bool {
        guard let show else { return false }
        let before = playingBefore
        return (show.cantBeJudged(bulbSpeed: model.flashingSpeed) || before.unknown)
               && !show.flashesAsJudged(bulbSpeed: model.flashingSpeed) && !before.flashes
    }

    /// A speed the show cues may change the scene the bulb was playing (see LightShow.speeds):
    /// whether that flashes at the fastest of them (as the console judges a speed), or can't be
    /// judged (a stored scene, an inline one setPilot doesn't know, or a custom scene whose
    /// timing can't be: its raw values, at a speed faster than it's on).
    private var playingBefore: (flashes: Bool, unknown: Bool) {
        guard let fastest = show?.speeds.max() else { return (false, false) }
        if Scripting.playingFlashes(at: fastest, model) != nil {
            let unknown = Scripting.playingCantJudge(at: fastest, model)
            return (!unknown, unknown)
        }
        return (false, Scripting.playingUnjudged(model) != nil)
    }

    /// Play or pause from outside the window (the Live Activity), where there's no asking: a
    /// flashing show not yet confirmed waits for Play in the window.
    func togglePlayFromOutside() {
        if isPlaying { pause(); return }
        if showFlashes, Flashing.asks, !confirmed {
            restoreNote = flashingNote
            #if os(iOS)
            LightShowLiveActivity.shared.needsTheApp(self)
            #endif
            return
        }
        play()
    }

    func play() {
        playNote = nil
        guard player.currentItem != nil else { return }
        // Asked about only where it flashes as judged now (LightShowView), or with asking off: a
        // run started without asking is asked about if it comes to flash (a faster speed, say).
        confirmed = confirmed || showFlashes || !Flashing.asks
        if runOver {
            // A new run: the last one's speed still to come (the light left as the show had it)
            // isn't this one's.
            speedTask?.cancel()
            speedTask = nil
            pendingSpeed = nil
        }
        runOver = false
        // a new run's, or the note asking for Play
        if saved == nil || Self.flashingNotes.contains(restoreNote ?? "") { restoreNote = nil }
        if duration > 0, time >= duration - 0.05 { seek(to: 0) }
        player.play()
    }

    func pause() { player.pause() }

    /// Stops, rewinds, and puts the light back (if set to).
    func stop() {
        player.pause()
        // Through seek(to:), so that until it lands a tick (a quick Play, say) doesn't take the
        // old time for the new place and send its state again.
        seek(to: 0)
        time = 0
        sentUpTo = nil
        currentCue = nil
        light = [:]
        restore()
        showPosition(at: 0) // a cue at the very start is the current one, as when seeking there
        #if os(iOS)
        LightShowLiveActivity.shared.end()
        #endif
    }

    func seek(to seconds: Double) {
        // no media to go to (a cue tapped with only a show open)
        guard player.currentItem != nil else { return }
        #if os(iOS)
        // The Live Activity's progress jumps too: at once, or once a drag of the position ends.
        defer { if !scrubbing { LightShowLiveActivity.shared.changed(self, now: true) } }
        #endif
        // The duration is 0 until it's known (or with no media): only the bottom limit then.
        let t = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        time = t
        sentUpTo = nil // a jump: send the state at the new place first, once the seek has landed
        seekGeneration += 1
        let generation = seekGeneration
        if !isPlaying { showPosition(at: t) } // while playing, the catch-up after the seek does it
        // A seek with a completion handler raises before the item is ready to play (still
        // loading, or failed): then a plain one, which needs no waiting for.
        guard player.currentItem?.status == .readyToPlay else {
            // No completion to wait for: treat it as landed once the player's time gets there
            // (or after a moment, if the item never becomes ready), so the time shown doesn't jump
            // back meanwhile.
            seeking = true
            plainSeek = (t, .now)
            player.seek(to: CMTime(seconds: t, preferredTimescale: 600))
            return
        }
        plainSeek = nil
        seeking = true
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero,
                    toleranceAfter: .zero) { _ in
            Task { @MainActor [weak self] in
                guard let self, self.seekGeneration == generation else { return }
                self.seeking = false
            }
        }
    }

    /// While the delay slider is dragged, nothing is sent: the state at the new point goes once
    /// it's let go of (sent cue by cue as the delay moved past them, a calm show could change the
    /// light many times a second).
    func setDelayDragging(_ on: Bool) {
        delayDragging = on
        if !on { delayChanged = .now }
    }

    /// While the transport slider is dragged, its value isn't overwritten by playback.
    func setScrubbing(_ on: Bool) {
        scrubbing = on
        #if os(iOS)
        if !on { LightShowLiveActivity.shared.changed(self, now: true) } // where the drag ended
        #endif
    }

    private func ended() {
        isPlaying = false
        // Cues the media ended before reaching (with a delay at or below 0 the show runs behind
        // the media, and a cue at the very end may fall after the last tick): sent now, as they'd
        // have been, unless the light's put back anyway.
        let end = duration + max(delay, 0) / 1000
        // (Only a seek to the end, or a new delay not sent yet: Stop, a tapped cue or a new show
        // also clear sentUpTo, and one of those just before the end notification isn't at the end.)
        if sentUpTo == nil, time >= duration - 0.05, let show, !show.cues.isEmpty {
            // A seek still landing as it ended (dragged or tapped to the very end), or a delay
            // changed just before: the state there, sent unless the light's put back anyway, and
            // shown either way.
            if restores { showPosition(at: duration) } else { catchUp(to: end, in: show) }
        } else if !restores, sentUpTo != nil, let show, nextCue < show.cues.count {
            let end = end + Self.slack
            let next = show.cues[nextCue...].firstIndex { $0.time > end } ?? show.cues.count
            if next > nextCue {
                let due = show.cues[nextCue..<next]
                nextCue = next
                currentCue = next - 1
                if due.count == 1, let cue = due.first {
                    send(cue.pilot)
                } else {
                    sendState(LightShow.state(after: due), trans: due.last?.pilot["trans"])
                }
                light = LightShow.state(after: show.cues[..<next])
            }
        }
        restore()
        #if os(iOS)
        LightShowLiveActivity.shared.end()
        #endif
    }

    /// Puts the light back if anything was sent (`saved` is set then), even if sending has since
    /// been turned off.
    /// The run has ended or stopped (restore ran) and not started again.
    @ObservationIgnored private var runOver = false
    /// This show was started with Play (which asks about flashing) since it was opened and last
    /// stopped.
    @ObservationIgnored private var confirmed = false

    private func restore() {
        runOver = true
        confirmed = false
        // A speed still to come would switch the bulb back on once it's put back; left as the
        // show has it, the speed still goes (the scene's, sent just before the end).
        if restores {
            speedTask?.cancel()
            speedTask = nil
            pendingSpeed = nil
        }
        guard let saved else { return }
        self.saved = nil
        if restores {
            let before = model.ticket
            restoreNote = model.restore(saved)
            // Kept for the change putting it back, so its reply doesn't replace it.
            if let note = restoreNote { model.keepNote(note, since: before) }
        }
    }

    // MARK: Sending

    /// About 100 times a second: follow the media's time and send the cues that are due.
    private func startTicking() {
        Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tick()
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
    }

    private func tick() {
        let now = CMTimeGetSeconds(player.currentTime())
        guard now.isFinite else { return }
        if let seek = plainSeek,
           abs(now - seek.to) < 0.05 || Date.now.timeIntervalSince(seek.at) > 2 {
            plainSeek = nil
            seeking = false
        }
        // Observed values change only when they need to: this runs 100 times a second.
        let playing = player.rate != 0
        if playing != isPlaying {
            // Started some other way than Play (a media key, Control Center): still a run.
            // A flashing show started without Play (a media key, Control Center), which asks first:
            // paused until Play.
            if playing, !confirmed, showFlashes, Flashing.asks {
                player.pause()
                restoreNote = flashingNote
                return
            }
            if playing, runOver {
                runOver = false
                if saved == nil { restoreNote = nil }
            }
            isPlaying = playing
        }
        // Not while a seek lands either: the player still has the old time until then.
        if !scrubbing, !seeking, abs(now - time) >= 0.05 || !playing {
            if now != time { time = now }
        }
        guard playing, let show, !show.cues.isEmpty else { return }
        // Nothing while the position is being dragged or a seek is landing: the state at the new
        // place goes once it's there, not once per step on the way.
        guard !scrubbing, !seeking else { return }
        // Nor while the delay is being changed (its slider dragged, or a stepper or key held), as
        // for the position: the highlight follows, and the state at the new point goes once the
        // delay has stayed put a moment.
        if delayDragging || Date.now.timeIntervalSince(delayChanged) < Self.delaySettle {
            let next = show.cues.firstIndex { $0.time > now + delay / 1000 + Self.slack }
                       ?? show.cues.count
            if (next > 0 ? next - 1 : nil) != currentCue { showPosition(at: now) }
            return
        }
        let showTime = now + delay / 1000
        // A jump (seek, a stall, starting, a new delay): send the state at the new place.
        if sentUpTo == nil || showTime < sentUpTo! - 0.05 || showTime > sentUpTo! + 0.5 {
            catchUp(to: showTime, in: show)
            return
        }
        var due: [LightShow.Cue] = []
        while nextCue < show.cues.count, show.cues[nextCue].time <= showTime + Self.slack {
            due.append(show.cues[nextCue])
            nextCue += 1
        }
        sentUpTo = showTime
        guard let last = due.last else { return }
        if due.count == 1 || showTime - due[0].time < 0.1 {
            for cue in due {
                send(cue.pilot)
                light = LightShow.state(after: show.cues[...cue.id]) // the next one sees this one's
            }
        } else {
            // Running behind (a slow tick): just the state they add up to, with the last one's fade
            // (`state(after:)` leaves fades out).
            sendState(LightShow.state(after: due), trans: last.pilot["trans"])
        }
        currentCue = last.id
        light = LightShow.state(after: show.cues[...last.id])
    }

    private func catchUp(to showTime: Double, in show: LightShow) {
        nextCue = show.cues.firstIndex { $0.time > showTime + Self.slack } ?? show.cues.count
        sentUpTo = showTime
        // The state at the new place is the whole story, its speed included (none, before the
        // first cue): a speed from before the jump is out of date.
        pendingSpeed = nil
        speedTask?.cancel()
        speedTask = nil
        guard nextCue > 0 else {
            currentCue = nil
            light = [:]
            return
        }
        // A cut, unless the latest cue has only just come due (playing from the start, or a seek
        // to a cue): then its own fade, as if it had been sent as it came.
        let latest = show.cues[nextCue - 1]
        let fresh = showTime - latest.time <= max(delay, 0) / 1000 + 0.1
        // (A cue without one gets the bulb's own fade, as it would sent alone.)
        let trans: Any? = fresh ? latest.pilot["trans"] : 0
        // The show's state at the new place first: sending goes by it (a speed held while off).
        currentCue = nextCue - 1
        light = LightShow.state(after: show.cues[..<nextCue])
        sendState(light, trans: trans)
    }

    /// Several cues' combined state, as one setPilot with the given fade. Speed only takes in a
    /// setPilot of its own, so it goes separately, after the scene.
    /// `trans` nil: none, so the bulb's own fade (as for a cue without one).
    private func sendState(_ combined: [String: Any], trans: Any?) {
        var state = combined
        let speed = state.removeValue(forKey: "speed")
        state["trans"] = trans // nil leaves it out
        // Anything besides the fade (which is there or not, as given).
        if state.keys.contains(where: { $0 != "trans" }) { send(state) }
        guard let speed else { return }
        pendingSpeed = speed // replaces any older one
        // Off: this state switches it off, or (speed alone) the show already has it off.
        let alone = !state.keys.contains(where: { $0 != "trans" })
        if state["state"] as? Bool == false || alone && light["state"] as? Bool == false {
            speedTask?.cancel() // off: it waits for the bulb to be switched on
            speedTask = nil
        } else {
            scheduleSpeed()
        }
    }

    /// Sends `pendingSpeed` in 300 ms (just after the setPilot that's gone or going now).
    private func scheduleSpeed() {
        speedTask?.cancel()
        speedTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let speed = self.pendingSpeed else { return }
            self.pendingSpeed = nil
            self.send(["speed": speed], followUp: true)
        }
    }

    /// The cue list's highlight and the stage's light for a place in the media, without sending:
    /// for seeking while paused, and a show opened part way through.
    private func showPosition(at mediaTime: Double) {
        guard let show else { return }
        let showTime = mediaTime + delay / 1000
        let next = show.cues.firstIndex { $0.time > showTime + Self.slack } ?? show.cues.count
        currentCue = next > 0 ? next - 1 : nil
        light = next > 0 ? LightShow.state(after: show.cues[..<next]) : [:]
    }

    /// `followUp`: a pending speed, being sent.
    private func send(_ pilot: [String: Any], followUp: Bool = false) {
        // A speed on its own while the show has the bulb off (`light` is the show's state so far)
        // would switch it on: hold it until a cue does.
        if pilot.keys.allSatisfy({ $0 == "speed" || $0 == "trans" }), let speed = pilot["speed"],
           light["state"] as? Bool == false {
            pendingSpeed = speed
            speedTask?.cancel()
            speedTask = nil
            return
        }
        let off = pilot["state"] as? Bool == false
        if !followUp {
            let replacing: Set<String> =
                ["r", "g", "b", "c", "w", "temp", "sceneId", "elm", "speed"]
            if pilot.keys.contains(where: replacing.contains) {
                pendingSpeed = nil // out of date: a new colour or scene, or a speed of its own
                speedTask?.cancel()
                speedTask = nil
            } else if off {
                speedTask?.cancel() // kept for when the bulb is switched back on
                speedTask = nil
            }
        }
        guard sendsToBulb else { return }
        // The first cue sent: remember the light to put back (whether it's put back is decided
        // when the show stops).
        // Not for a follow-up speed after the run has ended (the light not put back): that isn't
        // the start of a new one. One during a run (its first change only a speed) is.
        if saved == nil, !(followUp && runOver) { saved = model.savedLight; restoreNote = nil }
        model.sendLightCue(pilot)
        // On (a setPilot without "state": false switches it on), with a speed waiting: send it.
        // (A fade on its own isn't taken as switching it on, as elsewhere.)
        if !followUp, !off, pilot.keys.contains(where: { $0 != "trans" }), pendingSpeed != nil,
           speedTask == nil {
            scheduleSpeed()
        }
    }

    // MARK: Display

    /// Roughly the colour the show has the bulb at now.
    var swatch: RGB? {
        if let k = (light["temp"] as? NSNumber)?.intValue { return LightColour.temp(k).swatch }
        // A scene with no colour known for it (one sent inline, say) is lit all the same.
        if let id = (light["sceneId"] as? NSNumber)?.intValue {
            return Scenes.swatch(id) ?? LightColour.temp(3000).swatch
        }
        let ch = ["r", "g", "b", "c", "w"].map { Self.channel(light[$0]) }
        return LightColour.rgbcw(r: ch[0], g: ch[1], b: ch[2], c: ch[3], w: ch[4]).swatch
    }

    /// 0–1. A show file's numbers aren't checked: one out of range (or not finite) is shown as
    /// the nearest the bulb could take, not passed on to Int(), which traps.
    var brightness: Double {
        if light["state"] as? Bool == false { return 0 }
        let d = (light["dimming"] as? NSNumber)?.doubleValue ?? 100
        return d.isFinite ? ItemLimits.percent.asDouble.clamp(d) / 100 : 0
    }

    /// A colour channel from a show file, for showing: 0–255 (0 if missing or not finite), so
    /// adding two can't overflow.
    nonisolated static func channel(_ value: Any?) -> Int {
        guard let v = (value as? NSNumber)?.doubleValue, v.isFinite else { return 0 }
        return Int(ItemLimits.channel.asDouble.clamp(v))
    }

    nonisolated static func format(_ seconds: Double) -> String {
        // Int() traps on infinity and huge values (a media duration can be either).
        guard seconds.isFinite, seconds < 1e9 else { return "–" }
        // Rounded to hundredths first, so 59.996 is 1:00.00 rather than 0:60.00.
        let s = (max(seconds, 0) * 100).rounded() / 100
        let m = Int(s) / 60
        // An hour or more as h:mm:ss.ss, as a show file can give it.
        if m >= 60 { return String(format: "%d:%02d:%05.2f", m / 60, m % 60, s - Double(m * 60)) }
        return String(format: "%d:%05.2f", m, s - Double(m * 60))
    }

    /// The window or screen has gone: stop, and let go of the files. (The ticker ends by itself
    /// once nothing holds the player.)
    func close() {
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        settingsObserver = nil
        stop()
        player.replaceCurrentItem(with: nil)
        seekGeneration += 1
        seeking = false
        plainSeek = nil
        mediaName = nil
        mediaURL = nil // nor what Handoff offers
        show = nil
        showName = nil
        showURL = nil
        hasVideo = false
        duration = 0
        mediaAccess?.stopAccessingSecurityScopedResource()
        mediaAccess = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = false
        // Let audio the show interrupted (music in another app) carry on.
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }
}

extension Model {
    /// The light as it is, to put back after a light show.
    struct SavedLight {
        let values: LightValues
        let customScene: UUID?
        let isOn: Bool?
        /// The bulb it's from: another chosen since isn't given this one's light.
        let mac: String?
    }

    /// The custom scene only if it's known to play: one that isn't isn't put back as if it were.
    var savedLight: SavedLight {
        SavedLight(values: values, customScene: knownCustomScene?.id, isOn: isOn, mac: chosenMAC)
    }

    /// Nil, or why only part of it could be put back.
    @discardableResult
    func restore(_ saved: SavedLight) -> String? {
        // Another bulb chosen since: not this one's to put back (and the first isn't reached now).
        guard saved.mac == chosenMAC else {
            return "Another bulb was chosen during the show, so the light wasn't put back"
        }
        guard canControl else {
            return "The bulb wasn't answering when the show stopped, so the light wasn't put back"
        }
        // The show left it on. Off before: one setPilot with "state": false (the colour kept for
        // when it's switched on, with no flash of it now, and no speed, which would switch it on).
        // (Not known when the show started: as it is now.)
        if let was = saved.isOn { isOn = was }
        // A scene's speed too: the show may have changed it. A scene that can't be sent (Rhythm,
        // one newer than this app, a custom scene deleted meanwhile) would become another: only the
        // brightness and power go back then.
        let v = saved.values
        if v.mode == .scene, !Scenes.isKnown(v.sceneId),
           !(v.sceneId == Scenes.inlineCustom
             && saved.customScene.flatMap(library.customScene) != nil) {
            apply(v, fields: [.dimming])
            return "The scene from before (\(Scenes.name(v.sceneId))) can't be sent: only the brightness and power were put back"
        }
        // A custom scene that flashes as it is now (edited since, say): not started unasked; only
        // the brightness and power go back. Judged at the faster of its own speed and the bulb's
        // now: the speed is sent after the scene, which plays at the bulb's speed until then.
        if v.mode == .scene, v.sceneId == Scenes.inlineCustom, Flashing.asks,
           let scene = saved.customScene.flatMap(library.customScene),
           flashes(scene, speed: max(Int(v.speed), flashingSpeed)) {
            // (raw values: it only may)
            let unjudged = cantJudge(scene, speed: max(Int(v.speed), flashingSpeed))
            apply(v, fields: [.dimming])
            return "“\(scene.name)” \(unjudged ? "may flash" : "flashes") quickly, so it wasn't started again: only the brightness and power were put back"
        }
        // One of the bulb's stored scenes can't be judged, so it's asked about wherever it's
        // started: not started again unasked either.
        if v.mode == .scene, Scenes.isStoredSlot(v.sceneId), Flashing.asks {
            apply(v, fields: [.dimming])
            return "“\(Scenes.name(v.sceneId))” may flash quickly, so it wasn't started again: only the brightness and power were put back"
        }
        // Only now (it's being put back): not a deleted scene's ID above.
        if v.mode == .scene, v.sceneId == Scenes.inlineCustom { customSceneId = saved.customScene }
        apply(v, fields: v.mode == .scene ? [.colour, .dimming, .speed] : [.colour, .dimming])
        return nil
    }
}
