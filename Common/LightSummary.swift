import Foundation

/// How Siri and Shortcuts describe the light, the same on the iPhone, the Mac and the watch:
/// "Lounge: on, 2700 K, 60%" (with a CCT scale's name in brackets after the kelvin when on
/// one), or "Lounge: off".
enum LightSummary {
    /// `colour`: a temperature (as `temperature(_:scale:)` words it) or a scene's name; nil for
    /// a colour (RGBCW).
    static func text(bulb: String, on: Bool, colour: String?, brightness: Int) -> String {
        guard on else { return "\(bulb): off" }
        return "\(bulb): on, \(colour ?? "a colour"), \(brightness)%"
    }

    /// Its power not known (not read yet).
    static func unknown(bulb: String) -> String { "\(bulb): state not known yet" }

    /// A colour temperature, with the CCT scale it's on (nil for the bulb's own).
    static func temperature(_ kelvin: Int, scale: String?) -> String {
        "\(kelvin) K" + (scale.map { " (\($0))" } ?? "")
    }
}
