import Foundation

/// How long anything waits for the bulb, shared by the apps, the widgets and the watch, so every
/// path gives up at the same point (and nothing waits so long that a change lands late).
enum BulbTiming {
    /// How long each of a retried request's tries waits for an answer before the next goes (the
    /// first goes at once; after the last, it's given up on).
    static let tryWaits: [Double] = [0.4, 0.8, 1.5, 1.5, 1.5]
    /// How long a retried request has to be answered before it's given up on.
    static let replyWindow = tryWaits.reduce(0, +)
    /// How long anything waits for the bulb: a request's retries, and a moment more.
    static let answerTimeout = replyWindow + 0.3
    /// After a wait for the bulb came to nothing, how long further waits fail at once.
    static let notAnsweringHold = 10.0
}

/// Why something didn't go, worded the same wherever it's said (the runner, widgets, the watch).
enum BulbReasons {
    /// One of these (written as sentences for scripts and alerts) as a status line, which has no
    /// full stop: none at the end, and its sentences joined with a colon (or a semicolon, after
    /// one that has a colon already): "The bulb isn't answering: check it's powered…".
    static func statusLine(_ reason: String) -> String {
        let text = reason.hasSuffix(".") ? String(reason.dropLast()) : reason
        let sentences = text.components(separatedBy: ". ")
        guard var line = sentences.first else { return text }
        for next in sentences.dropFirst() {
            // Not a sentence's end (an abbreviation's, or no word after it): left as it was.
            guard let first = next.first, first.isLetter || first == "“", let last = line.last, last != "." else {
                line += ". " + next
                continue
            }
            line += (line.contains(":") ? "; " : ": ") + lowercasedStart(next)
        }
        return line
    }

    /// "Check it's…" as "check it's…"; a first word that isn't just capitalised ("WiZ", "I") as it is.
    private static func lowercasedStart(_ sentence: String) -> String {
        let word = sentence.prefix { $0.isLetter }
        guard word.count > 1, let first = word.first, first.isUppercase, word.dropFirst().allSatisfy(\.isLowercase) else {
            return sentence
        }
        return first.lowercased() + sentence.dropFirst()
    }

    /// The device the bulb is controlled from (the watch's iPhone, for the watch).
    private static var device: String {
        #if os(macOS)
        "Mac"
        #elseif os(iOS)
        isPad ? "iPad" : "iPhone"
        #else
        "iPhone"
        #endif
    }
    #if os(iOS)
    /// From the hardware model ("iPad13,4"), which any thread (and the widgets) can read; the
    /// simulator gives its own in the environment.
    private static let isPad: Bool = {
        if let sim = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return sim.hasPrefix("iPad") }
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return machine.hasPrefix("iPad")
    }()
    #endif
    static var notAnswering: String { "The bulb isn't answering. Check it's powered and on the same network as your \(device)." }
    static let presetGone = "That preset no longer exists."
    static let sceneGone = "That custom scene no longer exists."
    static let presetPartGone = "That preset can't be sent: its custom scene or CCT scale has been deleted."

    /// The setting that turns the question about flashing off, as Settings labels it.
    #if os(macOS)
    static let askSetting = "“Ask before playing it”"
    #else
    static let askSetting = "“Ask Before Playing It”"
    #endif

    /// A scene that flashes, where it can't be asked about (while the question is on). `fromWatch`:
    /// asked for on the watch (judged on the iPhone, which words it for the watch: a watch too old
    /// to ask gets this). `unknown`: one that can't be judged (stored on the bulb), so it may.
    /// With no name (an inline scene setPilot doesn't know), it's said without one.
    static func flashes(_ name: String, fromWatch: Bool = false, unknown: Bool = false) -> String {
        let what = unknown ? "may flash quickly (setPilot can't tell how fast it changes the light)" : "flashes quickly"
        let scene = name.isEmpty ? "That scene" : "“\(name)”"
        return "\(scene) \(what), so it's only started \(startedIn(fromWatch)), which asks first (or turn off \(askSetting) in setPilot's Settings)."
    }

    /// One of the bulb's stored scenes (Custom Mode 1–10), where it can't be asked about: it can't
    /// be judged for flashing, so it's refused as one that may flash while the question is on.
    /// `preset`: the preset of it that was asked for, if one was.
    static func stored(_ name: String, preset: String? = nil, fromWatch: Bool = false) -> String {
        flashes(preset ?? name, fromWatch: fromWatch, unknown: true)
    }

    /// A faster speed for one of the bulb's stored scenes that's playing, while the question is
    /// on: it may flash faster, so it's held where it is (in the app too; slower goes).
    static func storedSpeed(_ name: String, fromWatch: Bool = false) -> String {
        "“\(name)” is stored on the bulb and setPilot can't tell how fast it changes the light, so it isn't made faster from \(here(fromWatch)) (or turn off \(askSetting) in setPilot's Settings)."
    }

    /// A faster speed for an inline scene setPilot doesn't know (it hasn't sent one the bulb took
    /// since it opened, or something else may have replaced it): it can't be judged. Slower goes.
    /// `liveOff`: no live updates (off, or none got through), so a read can't show another
    /// device's scene and starting it again doesn't make it known: started with that speed instead.
    static func unknownSceneSpeed(fromWatch: Bool = false, liveOff: Bool = false) -> String {
        if liveOff {
            return "setPilot can't tell which custom scene is playing (without live updates from the bulb, another device's change wouldn't show), so it isn't made faster from \(here(fromWatch)). To play it faster, start it again with that speed \(startedIn(fromWatch)), which asks first (or turn off \(askSetting) in setPilot's Settings)."
        }
        return "setPilot can't tell which custom scene is playing (it hasn't started one since it opened, or another device or the console may have changed it since), so it isn't made faster from \(here(fromWatch)). Start the scene again to play it faster (or turn off \(askSetting) in setPilot's Settings)."
    }

    /// A speed that makes the custom scene playing flash, where it can't be asked about (while
    /// the question is on): it's already playing, so it's started again with that speed, which asks.
    static func playingFlashes(_ name: String, fromWatch: Bool = false) -> String {
        "Any faster and “\(name)” flashes quickly, so it isn't made faster from \(here(fromWatch)). To play it faster, start it again with that speed \(startedIn(fromWatch)), which asks first (or turn off \(askSetting) in setPilot's Settings)."
    }

    /// Where a speed was asked for: the watch (worded on the iPhone, `fromWatch`, or on it), or here.
    private static func here(_ fromWatch: Bool) -> String {
        #if os(watchOS)
        return "your watch"
        #else
        return fromWatch ? "your watch" : "here"
        #endif
    }

    /// Where a scene that scripting won't start (or speed up) is started: on the watch, the
    /// watch's app asks too; for a watch too old to ask (`fromWatch`, worded on the iPhone), the iPhone.
    private static func startedIn(_ fromWatch: Bool) -> String {
        #if os(watchOS)
        return "in setPilot on your watch or iPhone"
        #else
        return fromWatch ? "in setPilot on your iPhone" : "in setPilot"
        #endif
    }
}
