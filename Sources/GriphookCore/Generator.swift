import Foundation

/// Password generator options, spelled like `bw generate`.
/// Griphook validates them, then passes a canonical form to `bw generate`,
/// so the summary shown to the human matches what Bitwarden generates.
public struct GeneratorOptions: Equatable, Sendable {
    public var passphrase = false
    // Passwords
    public var uppercase = false
    public var lowercase = false
    public var number = false
    public var special = false
    public var length = 14
    public var minNumber = 0
    public var minSpecial = 0
    public var ambiguous = false
    // Passphrases
    public var words = 3
    public var separator = "-"
    public var capitalize = false
    public var includeNumber = false

    public init() {}

    /// Short flags that can be combined, as in `-ulns`.
    static let shortFlags: Set<Character> = ["u", "l", "n", "s", "p", "c"]
    static let booleanFlags: Set<String> = ["--uppercase", "--lowercase", "--number", "--special", "--passphrase",
                                            "--capitalize", "--includeNumber", "--ambiguous"]
    static let valueFlags: Set<String> = ["--length", "--words", "--minNumber", "--minSpecial", "--separator"]

    /// Whether `arg` is a generator option; `takesValue` when the next argument is its value.
    public static func recognizes(_ arg: String) -> (matches: Bool, takesValue: Bool) {
        if booleanFlags.contains(arg) { return (true, false) }
        if valueFlags.contains(arg) { return (true, true) }
        if let eq = arg.firstIndex(of: "="), valueFlags.contains(String(arg[..<eq])) { return (true, false) }
        if arg.count >= 2, arg.hasPrefix("-"), !arg.hasPrefix("--"), arg.dropFirst().allSatisfy({ shortFlags.contains($0) }) {
            return (true, false)
        }
        return (false, false)
    }

    /// Parses generator arguments already split out by `recognizes`.
    public init(arguments args: [String]) throws {
        var passwordOnly: [String] = []
        var passphraseOnly: [String] = []
        var index = 0
        func value(_ flag: String, inline: String?) throws -> String {
            if let inline { return inline }
            guard index + 1 < args.count else { throw GriphookError.usage("\(flag) needs a value.") }
            index += 1
            return args[index]
        }
        func integer(_ flag: String, _ text: String, _ range: ClosedRange<Int>) throws -> Int {
            guard let n = Int(text), range.contains(n) else {
                throw GriphookError.usage("\(flag) must be a whole number from \(range.lowerBound) to \(range.upperBound).")
            }
            return n
        }
        while index < args.count {
            let arg = args[index]
            var flag = arg
            var inline: String?
            if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
                flag = String(arg[..<eq])
                inline = String(arg[arg.index(after: eq)...])
            }
            switch flag {
            case "--uppercase": uppercase = true; passwordOnly.append(flag)
            case "--lowercase": lowercase = true; passwordOnly.append(flag)
            case "--number": number = true; passwordOnly.append(flag)
            case "--special": special = true; passwordOnly.append(flag)
            case "--ambiguous": ambiguous = true; passwordOnly.append(flag)
            case "--passphrase": passphrase = true
            case "--capitalize": capitalize = true; passphraseOnly.append(flag)
            case "--includeNumber": includeNumber = true; passphraseOnly.append(flag)
            case "--length": length = try integer(flag, try value(flag, inline: inline), 5...128); passwordOnly.append(flag)
            case "--minNumber": minNumber = try integer(flag, try value(flag, inline: inline), 0...9); passwordOnly.append(flag)
            case "--minSpecial": minSpecial = try integer(flag, try value(flag, inline: inline), 0...9); passwordOnly.append(flag)
            case "--words": words = try integer(flag, try value(flag, inline: inline), 3...20); passphraseOnly.append(flag)
            case "--separator":
                let text = try value(flag, inline: inline)
                switch text {
                case "space": separator = " "
                case "empty": separator = ""
                default:
                    guard text.count == 1 else { throw GriphookError.usage("--separator takes one character, space or empty.") }
                    separator = text
                }
                passphraseOnly.append(flag)
            default:
                guard arg.count >= 2, arg.hasPrefix("-"), !arg.hasPrefix("--"),
                      arg.dropFirst().allSatisfy({ GeneratorOptions.shortFlags.contains($0) }) else {
                    throw GriphookError.usage("Unknown generator option \(arg).")
                }
                for letter in arg.dropFirst() {
                    switch letter {
                    case "u": uppercase = true; passwordOnly.append("-u")
                    case "l": lowercase = true; passwordOnly.append("-l")
                    case "n": number = true; passwordOnly.append("-n")
                    case "s": special = true; passwordOnly.append("-s")
                    case "p": passphrase = true
                    default: capitalize = true; passphraseOnly.append("-c")
                    }
                }
            }
            index += 1
        }
        if passphrase, let flag = passwordOnly.first {
            throw GriphookError.usage("\(flag) is for passwords, not passphrases (-p).")
        }
        if !passphrase, let flag = passphraseOnly.first {
            throw GriphookError.usage("\(flag) is for passphrases; add -p.")
        }
        if !passphrase {
            // Bitwarden's default when no character set is named.
            if !uppercase && !lowercase && !number && !special {
                uppercase = true; lowercase = true; number = true
            }
            if minNumber > 0 { number = true }
            if minSpecial > 0 { special = true }
            if minNumber + minSpecial > length {
                throw GriphookError.usage("--minNumber plus --minSpecial is more than --length.")
            }
        }
    }

    /// The options for `bw generate`, always explicit.
    public var bitwardenArguments: [String] {
        if passphrase {
            var args = ["--passphrase", "--words", String(words),
                        "--separator", separator == " " ? "space" : separator.isEmpty ? "empty" : separator]
            if capitalize { args.append("--capitalize") }
            if includeNumber { args.append("--includeNumber") }
            return args
        }
        var args: [String] = []
        if uppercase { args.append("--uppercase") }
        if lowercase { args.append("--lowercase") }
        if number { args.append("--number") }
        if special { args.append("--special") }
        args += ["--length", String(length)]
        if minNumber > 0 { args += ["--minNumber", String(minNumber)] }
        if minSpecial > 0 { args += ["--minSpecial", String(minSpecial)] }
        if ambiguous { args.append("--ambiguous") }
        return args
    }

    /// "24 characters: uppercase, lowercase, numbers and symbols"
    /// or "passphrase of 5 words separated by -, capitalized".
    public var summary: String {
        if passphrase {
            let sep: String
            switch separator {
            case " ": sep = "spaces"
            case "": sep = "nothing"
            default: sep = separator
            }
            var text = "passphrase of \(words) words separated by \(sep)"
            if capitalize { text += ", capitalized" }
            if includeNumber { text += ", with a number" }
            return text
        }
        var sets: [String] = []
        if uppercase { sets.append("uppercase") }
        if lowercase { sets.append("lowercase") }
        if number { sets.append(minNumber > 0 ? "at least \(minNumber) numbers" : "numbers") }
        if special { sets.append(minSpecial > 0 ? "at least \(minSpecial) symbols" : "symbols") }
        var text = "\(length) characters: \(joinedList(sets))"
        if ambiguous { text += ", no look-alike characters" }
        return text
    }
}

/// Where a new password comes from.
public enum PasswordSource: Equatable, Sendable {
    /// Generated by Bitwarden after the human approves.
    case generate(GeneratorOptions)
    /// Read by the agent from a file before the window opens.
    case supplied(String)

    /// "Generated: 24 characters: uppercase, …" or "Supplied by the agent: 18 characters".
    public var summary: String {
        switch self {
        case .generate(let options): return "Generated by Bitwarden, " + options.summary
        case .supplied(let value): return "Supplied by the agent, \(value.count) characters"
        }
    }
}
