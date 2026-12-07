import XCTest

final class URLCommandTests: XCTestCase {
    private func command(_ s: String) -> ScriptCommand? {
        try? URLCommands.command(from: URL(string: s)!).get()
    }

    /// Sorted keys: an encoder's key order isn't fixed from one run to the next.
    private func encoded(_ c: ScriptCommand?) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return c.flatMap { try? encoder.encode($0) }.map { String(decoding: $0, as: UTF8.self) }
    }

    func testActions() {
        XCTAssertEqual(encoded(command("setpilot://power?on=toggle")), encoded(.power(nil)))
        XCTAssertEqual(encoded(command("setpilot://power?on=off")), encoded(.power(false)))
        XCTAssertEqual(encoded(command("setpilot://x-callback-url/brightness?level=40")),
                       encoded(.brightness(40)))
        XCTAssertEqual(encoded(command("setpilot://dimmer?step=5")), encoded(.adjustBrightness(-5)))
        XCTAssertEqual(encoded(command("setpilot://brighter")), encoded(.adjustBrightness(10)))
        XCTAssertEqual(encoded(command("setpilot://brighter?step=100")),
                       encoded(.adjustBrightness(100)))
        // A step is 1–100; the action says which way.
        for bad in ["0", "101", "-5"] {
            guard case .failure(let error) =
                URLCommands.command(from: URL(string: "setpilot://dimmer?step=\(bad)")!) else {
                return XCTFail("step=\(bad) was taken")
            }
            XCTAssertEqual(error.code, .badArguments)
        }
        XCTAssertEqual(encoded(command("setpilot://scene?name=Ocean&speed=150&on=1")),
                       encoded(.scene("Ocean", speed: 150, power: true)))
        XCTAssertEqual(encoded(command("setpilot://temperature?kelvin=2700&scale=bulb")),
                       encoded(.temperature(2700, scale: "bulb", power: nil)))
        XCTAssertEqual(encoded(command("setpilot://colour?r=255&w=10")),
                       encoded(.colour(r: 255, g: 0, b: 0, c: 0, w: 10, power: nil)))
    }

    func testSetAndFade() {
        let url = URL(string: "setpilot://set?scene=Warm+white&brightness=40&power=on&fade=2000")!
        XCTAssertEqual(encoded(try? URLCommands.command(from: url).get()),
                       encoded(.set(ScriptChange(scene: "Warm white", brightness: 40,
                                                 power: true))))
        XCTAssertEqual(URLCommands.fade(from: url), 2000)
        XCTAssertEqual(encoded(command("setpilot://set?rgb=255,0,10")),
                       encoded(.set(ScriptChange(rgbcw: [255, 0, 10]))))
        XCTAssertEqual(encoded(command("setpilot://list?what=presets")), encoded(.list(.presets)))
    }

    func testCallbacksOpenOnlyWebLinksAndShortcuts() throws {
        let state =
            LightState(bulb: .init(name: "Desk", mac: "aabbcc000001", address: "192.168.1.2"),
                       link: "connected", on: true, mode: "rgbcw", dimming: 50)
        let done = ScriptResult(state: state)
        let failed = ScriptResult(error: ScriptError(code: .notFound, message: "No"))
        func link(_ success: String, _ error: String) -> URL {
            var c = URLComponents(string: "setpilot://x-callback-url/get")!
            c.queryItems = [URLQueryItem(name: "x-success", value: success),
                            URLQueryItem(name: "x-error", value: error)]
            return c.url!
        }
        // Web links are opened, for either key and in any letter case.
        for target in ["http://example.com/done", "https://example.com/done?from=setpilot",
                       "HTTPS://Example.com/done"] {
            let back = try XCTUnwrap(URLCommands.callback(for: link(target, target), result: done),
                                     target)
            XCTAssertNotNil(
                URLComponents(url: back, resolvingAgainstBaseURL: false)?.queryItems?.first {
                    $0.name == "state"
                }, target)
            XCTAssertNotNil(URLCommands.callback(for: link(target, target), result: failed), target)
        }
        let ok = try XCTUnwrap(URLCommands.callback(for: link("https://ok", "https://err"),
                                                    result: done))
        XCTAssertFalse(ok.absoluteString.contains("aabbcc000001"), "no MAC in callbacks")
        XCTAssertFalse(ok.absoluteString.contains("192.168"), "no address in callbacks")
        // Every other scheme isn't, setPilot's own and other apps' included.
        for other in ["mailto:someone@example.com",
                      "file:///Applications/Calculator.app",
                      "data:text/html,hello",
                      "javascript:void(0)",
                      "setpilot://power?on=toggle",
                      "SETPILOT://x-callback-url/get",
                      "drafts://x-callback-url/create?text=Example",
                      "ftp://example.com/a",
                      "http:/example.com",
                      "https:example.com"] {
            XCTAssertNil(URLCommands.callback(for: link(other, other), result: done), other)
            XCTAssertNil(URLCommands.callback(for: link(other, other), result: failed), other)
            guard case .refused(let reason) =
                    URLCommands.callbackAnswer(for: link(other, other), result: done) else {
                XCTFail(other); continue
            }
            XCTAssertTrue(reason.contains("http or https"), "\(other): \(reason)")
        }
    }

    func testShortcutsCallbacksTakeOnlyTheFormShortcutsAdds() throws {
        let state = LightState(bulb: .init(name: "Desk"), link: "connected", on: true,
                               mode: "rgbcw", dimming: 50)
        let done = ScriptResult(state: state)
        let failed = ScriptResult(error: ScriptError(code: .notFound, message: "No"))
        let id = "0F3C2A64-1B7E-4C55-9D0A-7A1E5B2C9D11"
        func link(_ success: String, _ error: String = "https://err") -> URL {
            var c = URLComponents(string: "setpilot://x-callback-url/get")!
            c.queryItems = [URLQueryItem(name: "x-success", value: success),
                            URLQueryItem(name: "x-error", value: error)]
            return c.url!
        }
        // What Open X-Callback URL adds.
        let ok = try XCTUnwrap(URLCommands.callback(
            for: link("shortcuts://x-callback-url/ic-success/\(id)"), result: done))
        XCTAssertEqual(ok.host(), "x-callback-url")
        XCTAssertTrue(ok.path().hasPrefix("/ic-success/"))
        XCTAssertNotNil(
            URLComponents(url: ok, resolvingAgainstBaseURL: false)?.queryItems?.first {
                $0.name == "state"
            })
        XCTAssertNotNil(URLCommands.callback(for: link("https://ok",
                                                       "shortcuts://x-callback-url/ic-error/\(id)"),
                                             result: failed))
        XCTAssertNotNil(URLCommands.callback(
            for: link("SHORTCUTS://X-Callback-URL/ic-success/\(id.lowercased())"), result: done))
        // The same form under Shortcuts' other schemes.
        for scheme in ["shortcuts-production", "workflow"] {
            XCTAssertNotNil(
                URLCommands.callback(for: link("\(scheme)://x-callback-url/ic-success/\(id)"),
                                     result: done), scheme)
            XCTAssertNotNil(
                URLCommands.callback(for: link("https://ok",
                                               "\(scheme)://x-callback-url/ic-error/\(id)"),
                                     result: failed), scheme)
        }
        // Anything else under shortcuts:// isn't opened.
        for other in ["shortcuts://run-shortcut?name=Example",
                      "shortcuts://x-callback-url/run-shortcut?name=Example",
                      "shortcuts://open-shortcut?name=Example",
                      "shortcuts://create-shortcut",
                      "shortcuts://import-shortcut?url=https://example.com/a",
                      "shortcuts://",
                      "shortcuts://x-callback-url/ic-success",
                      "shortcuts://x-callback-url/ic-success/not-a-uuid",
                      "shortcuts://x-callback-url/ic-success/\(id)/more",
                      "shortcuts://x-callback-url/ic-success/\(id)?name=Example",
                      "shortcuts://x-callback-url/ic-success/\(id)#more",
                      "shortcuts://user@x-callback-url/ic-success/\(id)",
                      "shortcuts://other/ic-success/\(id)",
                      // Each key takes only its own.
                      "shortcuts://x-callback-url/ic-error/\(id)"] {
            XCTAssertNil(URLCommands.callback(for: link(other), result: done), other)
        }
        XCTAssertNil(URLCommands.callback(for: link("https://ok",
                                                    "shortcuts://x-callback-url/ic-success/\(id)"),
                                          result: failed))
        XCTAssertNil(URLCommands.callback(for: link("https://ok",
                                                    "shortcuts://run-shortcut?name=Example"),
                                          result: failed))
        // Nor under the app's other schemes (any letter case), or one named like them.
        for scheme in ["shortcuts-production", "workflow", "Shortcuts-Production", "WORKFLOW",
                       "shortcuts-dev", "workflow-production"] {
            for other in ["\(scheme)://run-shortcut?name=Example",
                          "\(scheme)://x-callback-url/run-shortcut?name=Example",
                          "\(scheme)://x-callback-url/run-workflow?name=Example",
                          "\(scheme)://run-workflow?name=Example",
                          "\(scheme)://open-shortcut?name=Example",
                          "\(scheme)://import-shortcut?url=https://example.com/a",
                          "\(scheme):run-shortcut?name=Example",
                          "\(scheme)://",
                          "\(scheme)://x-callback-url/ic-success/\(id)?name=Example",
                          "\(scheme)://x-callback-url/ic-error/\(id)"] {
                XCTAssertNil(URLCommands.callback(for: link(other), result: done), other)
            }
            XCTAssertNil(URLCommands.callback(for: link("https://ok",
                                                        "\(scheme)://run-shortcut?name=Example"),
                                              result: failed), scheme)
            XCTAssertNil(
                URLCommands.callback(for: link("https://ok",
                                               "\(scheme)://x-callback-url/ic-success/\(id)"),
                                     result: failed), scheme)
        }
    }

    func testRefusedCallbacksAreToldApartFromNone() {
        let state = LightState(bulb: .init(name: "Desk"), link: "connected", on: true,
                               mode: "rgbcw", dimming: 50)
        let done = ScriptResult(state: state)
        let failed = ScriptResult(error: ScriptError(code: .notFound, message: "No"))
        func answer(_ link: String, _ result: ScriptResult) -> URLCommands.Callback {
            URLCommands.callbackAnswer(for: URL(string: link)!, result: result)
        }
        XCTAssertEqual(answer("setpilot://get", done), .absent)
        XCTAssertEqual(answer("setpilot://get?x-success=", done), .absent)
        // Only the key that goes counts: a failure with no x-error has none, whatever x-success is.
        XCTAssertEqual(answer("setpilot://get?x-success=https://ok", failed), .absent)
        if case .open(let back) = answer("setpilot://get?x-success=https://ok", done) {
            XCTAssertEqual(back.host(), "ok")
        } else {
            XCTFail("a web callback is opened")
        }
        let refused: [(String, ScriptResult, [String])] = [
            ("setpilot://get?x-success=shortcuts://run-shortcut?name=Example", done,
             ["x-success", "shortcuts:", "Open X-Callback URL"]),
            ("setpilot://get?x-success=shortcuts-production://x-callback-url/run-shortcut?name=Example", done, ["x-success", "shortcuts-production:"]),
            ("setpilot://get?x-error=workflow://run-workflow?name=Example", failed,
             ["x-error", "workflow:"]),
            ("setpilot://get?x-success=file:///Applications/Calculator.app", done,
             ["x-success", "http or https", "Shortcuts"]),
            ("setpilot://get?x-error=drafts://x-callback-url/create", failed,
             ["x-error", "http or https", "Shortcuts"]),
            ("setpilot://get?x-success=nothing", done, ["x-success", "isn't a link"]),
        ]
        for (link, result, words) in refused {
            guard case .refused(let reason) = answer(link, result) else { XCTFail(link); continue }
            for word in words { XCTAssertTrue(reason.contains(word), "\(link): \(reason)") }
        }
    }

    func testBadLinks() {
        if case .failure(let e) =
            URLCommands.command(from: URL(string: "setpilot://setUserConfig?x=1")!) {
            XCTAssertEqual(e.code, .badArguments)
        } else {
            XCTFail("raw methods aren't actions")
        }
        if case .success = URLCommands.command(from: URL(string: "setpilot://brightness")!) {
            XCTFail("needs a level")
        }
        // A speed that doesn't go with the action is said, not dropped.
        if case .success =
            URLCommands.command(from: URL(string: "setpilot://custom-scene?name=Foo&speed=200")!) {
            XCTFail("a custom scene's speed goes with set")
        }
        for link in ["colour?r=255", "preset?name=Evening", "brightness?level=40",
                     "temperature?kelvin=2700", "power?on=on",
                     "brighter", "get", "list?what=presets"] {
            let url = URL(string: "setpilot://\(link)\(link.contains("?") ? "&" : "?")speed=100")!
            guard case .failure(let e) = URLCommands.command(from: url) else {
                XCTFail("\(link): speed doesn't go with it")
                continue
            }
            XCTAssertEqual(e.code, .badArguments)
        }
        // Where a speed does go.
        for link in ["scene?name=Ocean&speed=100", "speed?value=100", "set?custom=Foo&speed=100"] {
            guard case .success = URLCommands.command(from: URL(string: "setpilot://\(link)")!)
            else {
                XCTFail("\(link): a speed goes with it")
                continue
            }
        }
    }

    func testOnAndFadeRules() {
        func fails(_ link: String, _ why: String) {
            guard case .failure(let e) =
                URLCommands.command(from: URL(string: "setpilot://\(link)")!) else {
                return XCTFail("\(link): \(why)")
            }
            XCTAssertEqual(e.code, .badArguments, link)
        }
        // on= only where it switches the bulb on, and only true or false there.
        fails("brightness?level=40&on=1", "on doesn't go with brightness")
        fails("preset?name=Evening&on=1", "on doesn't go with a preset")
        fails("set?brightness=40&on=1", "set takes power=, not on=")
        fails("colour?r=255&on=maybe", "on is true or false")
        fails("power?on=maybe", "on is true, false or toggle")
        XCTAssertEqual(encoded(command("setpilot://colour?r=255&on=yes")),
                       encoded(.colour(r: 255, g: 0, b: 0, c: 0, w: 0, power: true)))
        // on=false leaves the power as it is (only true means anything).
        XCTAssertEqual(encoded(command("setpilot://temperature?kelvin=2700&on=false")),
                       encoded(.temperature(2700, scale: nil, power: nil)))
        XCTAssertEqual(encoded(command("setpilot://custom-scene?name=Foo&on=true")),
                       encoded(.customScene("Foo", power: true)))
        // A fade only on a change, and a whole number.
        fails("get?fade=500", "a fade doesn't go with get")
        fails("list?what=presets&fade=500", "a fade doesn't go with list")
        fails("switch?bulb=Desk&fade=500", "a fade doesn't go with switching bulbs")
        fails("brightness?level=40&fade=soon", "fade has to be a whole number")
        XCTAssertNotNil(command("setpilot://brightness?level=40&fade=500"))
        XCTAssertEqual(
            URLCommands.fade(from: URL(string: "setpilot://preset?name=Evening&fade=1500")!), 1500)
    }

    func testCallbacks() throws {
        let url =
            URL(string: "setpilot://x-callback-url/get?x-success=https://ok&x-error=https://err")!
        let state = LightState(bulb: .init(name: "Desk", mac: nil, address: nil), link: "connected",
                               on: true, mode: "rgbcw", dimming: 50)
        let ok = try XCTUnwrap(URLCommands.callback(for: url, result: ScriptResult(state: state)))
        XCTAssertEqual(ok.host(), "ok")
        let stateJSON = try XCTUnwrap(
            URLComponents(url: ok, resolvingAgainstBaseURL: false)?.queryItems?.first {
                $0.name == "state"
            }?.value)
        XCTAssertEqual(try JSONDecoder().decode(LightState.self, from: Data(stateJSON.utf8)), state)
        let err = try XCTUnwrap(URLCommands.callback(
            for: url, result: ScriptResult(error: ScriptError(code: .notAnswering, message: "No"))))
        XCTAssertEqual(err.host(), "err")
        XCTAssertTrue(err.absoluteString.contains("errorCode=not-answering"))
        // A "+" is encoded, so a page reading the query doesn't take it for a space.
        let plus = try XCTUnwrap(URLCommands.callback(
            for: url,
            result: ScriptResult(error: ScriptError(code: .notFound, message: "No Red+Blue"))))
        XCTAssertTrue(plus.absoluteString.contains("Red%2BBlue"))
        XCTAssertNil(URLCommands.callback(for: URL(string: "setpilot://get")!,
                                          result: ScriptResult(state: state)))
        // Its name is matched without regard to case, like every other parameter.
        let upper =
            URL(string: "setpilot://x-callback-url/get?X-Success=https://ok&X-ERROR=https://err")!
        XCTAssertEqual(URLCommands.callback(for: upper, result: ScriptResult(state: state))?.host(),
                       "ok")
        XCTAssertEqual(
            URLCommands.callback(
                for: upper, result: ScriptResult(error: ScriptError(code: .notFound, message: "No"))
            )?.host(),
            "err")
    }
}

final class ScriptProtocolTests: XCTestCase {
    func testRequestsRoundTrip() throws {
        let request = ScriptRequest(command: .temperature(3000, scale: "Warm", power: true),
                                    watch: nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(request)
        let back = try JSONDecoder().decode(ScriptRequest.self, from: data)
        XCTAssertEqual(try encoder.encode(back), data)
    }

    /// Checked before a command waits for the bulb, so a wrong number is said at once (exit 2),
    /// not taken for a bulb that isn't answering.
    func testArgumentRanges() {
        XCTAssertNil(ScriptRanges.brightness(1))
        XCTAssertNil(ScriptRanges.brightness(100))
        XCTAssertEqual(ScriptRanges.brightness(0), "Brightness is 1–100.")
        XCTAssertEqual(ScriptRanges.brightness(500), "Brightness is 1–100.")

        XCTAssertNil(ScriptRanges.step(-100))
        XCTAssertNil(ScriptRanges.step(100))
        for step in [0, 101, -101, Int.max, Int.min] {
            XCTAssertEqual(ScriptRanges.step(step), "The step is −100 to 100, and not 0.")
        }

        XCTAssertNil(ScriptRanges.colour([255, 0, 0]))
        XCTAssertNil(ScriptRanges.colour([0, 0, 0, 0, 1]))
        XCTAssertEqual(ScriptRanges.colour([1, 2]), "A colour is r, g, b, and optionally c and w.")
        XCTAssertEqual(ScriptRanges.colour([1, 2, 3, 4, 5, 6]),
                       "A colour is r, g, b, and optionally c and w.")
        XCTAssertEqual(ScriptRanges.colour([300, 0, 0]), "Each channel is 0–255.")
        XCTAssertEqual(ScriptRanges.colour([0, 0, 0, -1, 0]), "Each channel is 0–255.")
        XCTAssertEqual(ScriptRanges.colour([0, 0, 0]),
                       "At least one channel has to be above 0 (the bulb refuses all zeros).")
    }

    func testExitCodesAreDistinct() {
        let codes: [ScriptError.Code] = [.notAnswering, .refused, .notApplied, .noBulb, .notFound,
                                         .badArguments, .appUnavailable]
        let exits = codes.map { ScriptError(code: $0, message: "").exitCode }
        XCTAssertEqual(Set(exits).count, codes.count)
        XCTAssertFalse(exits.contains(0))
        XCTAssertFalse(exits.contains(1))
    }

    func testAppGroupNeedsATeam() {
        // The test bundle has no SetPilotAppGroup key: no team, no shared container.
        XCTAssertNil(ScriptSocket.appGroup)
    }
}

final class CLIWordsTests: XCTestCase {
    func testOptionsEndAtADoubleDash() {
        let split = CLIWords.split(["--json", "preset", "--", "--Late", "Night"])
        XCTAssertEqual(split.options, ["--json", "preset"])
        XCTAssertEqual(split.names, ["--Late", "Night"])
        XCTAssertEqual(CLIWords.split(["scene", "Ocean"]).names, [])
        XCTAssertNil(CLIWords.unknownOption(in: split.options.filter { $0 != "--json" }))
    }

    func testUnknownOptionsAreFound() {
        // What's left once the known options are taken.
        XCTAssertEqual(CLIWords.unknownOption(in: ["scene", "Ocean", "--sped", "150"]), "--sped")
        XCTAssertEqual(CLIWords.unknownOption(in: ["preset", "Evening", "--fade=500"]),
                       "--fade=500")
        XCTAssertNil(CLIWords.unknownOption(in: ["custom", "Party", "-x"]))
        XCTAssertNil(CLIWords.unknownOption(in: ["brighter", "5"]))
    }

    func testHelpAnywhere() {
        XCTAssertTrue(CLIWords.asksForHelp(["custom", "Party", "--help"]))
        XCTAssertTrue(CLIWords.asksForHelp(["switch", "Desk", "-h"]))
        XCTAssertFalse(CLIWords.asksForHelp(CLIWords.split(["switch", "--", "-h"]).options))
    }
}
