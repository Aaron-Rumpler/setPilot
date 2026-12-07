import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Running setpilot:// links (parsed in Scripting/URLCommandParsing.swift).

extension URLCommands {
    /// Runs a setpilot:// link, then opens its callback (if it has one).
    @MainActor
    static func handle(_ url: URL, model: Model) async {
        // A preset or scene shared with you (ItemSharing.swift), or a shared file opened here:
        // added once you confirm.
        if url.isFileURL { IncomingItems.shared.take(file: url); return }
        if url.host()?.lowercased() == "import" { IncomingItems.shared.take(link: url); return }
        let result: ScriptResult
        let mark = model.actionMark
        switch command(from: url) {
        case .success(let command):
            var r = await Scripting.run(command, fade: fade(from: url), on: model)
            // Bulbs by name only: their MACs and addresses aren't for a web page (as in the state).
            if case .list(.bulbs) = command {
                r.items = r.items?.map { ScriptItem(name: $0.name, id: "") }
            }
            result = r
        case .failure(let error): result = ScriptResult(state: nil, error: error)
        }
        let back: URL
        switch callbackAnswer(for: url, result: result) {
        case .open(let link): back = link
        case .absent:
            // Without a callback, a failure shows as the status (there's nowhere else to say it).
            if let error = result.error {
                model.report(BulbReasons.statusLine(error.message), since: mark)
            }
            return
        case .refused(let reason):
            // One given but not opened: said, after the failure if there was one, so a shortcut
            // left waiting for its answer has a reason shown.
            let failure = result.error.map {
                $0.message.hasSuffix(".") ? $0.message + " " : $0.message + ". "
            } ?? ""
            model.report(BulbReasons.statusLine(failure + reason), since: mark)
            return
        }
        #if os(macOS)
        NSWorkspace.shared.open(back)
        #else
        _ = await UIApplication.shared.open(back)
        #endif
    }
}
