import Foundation

/// How the command-line tool reads its words, kept here so it can be tested (setpilotCLI/main.swift
/// is the rest of the tool).
enum CLIWords {
    /// The words up to a bare "--", where options are looked for, and those after it, which are
    /// taken as they are (a name that starts with "--", say).
    static func split(_ words: [String]) -> (options: [String], names: [String]) {
        guard let end = words.firstIndex(of: "--") else { return (words, []) }
        return (Array(words[..<end]), Array(words[(end + 1)...]))
    }

    /// Whether the words before any "--" ask for the usage, wherever they are.
    static func asksForHelp(_ options: [String]) -> Bool {
        options.contains("-h") || options.contains("--help")
    }

    /// The first word that looks like an option ("--…") once the options the tool knows are taken:
    /// a mistyped or unknown one, refused rather than taken as part of a name.
    static func unknownOption(in words: [String]) -> String? {
        words.first { $0.hasPrefix("--") }
    }
}
