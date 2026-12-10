import Foundation

/// `griphook create` or `griphook update` as typed by the agent.
public struct WriteRequest: Equatable, Sendable {
    public var message = ""
    /// update: the item ID or exact name.
    public var item: String?
    /// create: the new item's name. create and update: username and websites to add.
    public var name: String?
    public var username: String?
    public var uris: [String] = []
    /// update: hosts whose websites are removed.
    public var removeHosts: [String] = []
    public var password: PasswordSource?
    public var giveOld = false
}

public enum WriteCommand: String, Sendable {
    case create, update, delete
}

/// Longest password accepted from a file.
let maxSuppliedPasswordLength = 1024

/// Parses `create` and `update` arguments. Generator options (`-ulns --length 24`)
/// mean "generate"; `--password-file FILE` (or `-` for stdin) supplies one instead.
/// `readFile` is injectable for tests.
public func parseWriteArguments(_ command: WriteCommand, _ args: [String],
                                readFile: (String) throws -> Data = defaultReadPasswordFile) throws -> WriteRequest {
    var request = WriteRequest()
    var message: String?
    var generatorArgs: [String] = []
    var generate = false
    var passwordFile: String?
    let help = "See `griphook \(command.rawValue) --help`."
    var index = 0

    func value(_ flag: String, _ inline: String?) throws -> String {
        if let inline { return inline }
        guard index + 1 < args.count else { throw GriphookError.usage("\(flag) needs a value.") }
        index += 1
        return args[index]
    }

    while index < args.count {
        let arg = args[index]
        let recognized = GeneratorOptions.recognizes(arg)
        if recognized.matches {
            generatorArgs.append(arg)
            if recognized.takesValue {
                guard index + 1 < args.count else { throw GriphookError.usage("\(arg) needs a value.") }
                index += 1
                generatorArgs.append(args[index])
            }
            index += 1
            continue
        }
        var flag = arg
        var inline: String?
        if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
            flag = String(arg[..<eq])
            inline = String(arg[arg.index(after: eq)...])
        }
        switch (command, flag) {
        case (_, "-m"), (_, "--message"): message = try value(flag, inline)
        case (.create, "--generate"), (.update, "--generate"): generate = true
        case (.create, "--password-file"), (.update, "--password-file"): passwordFile = try value(flag, inline)
        case (.update, "-i"), (.update, "--item"), (.delete, "-i"), (.delete, "--item"):
            request.item = try value(flag, inline).trimmingCharacters(in: .whitespaces)
        case (.update, "--with-old"): request.giveOld = true
        case (.create, "--name"): request.name = try value(flag, inline).trimmingCharacters(in: .whitespacesAndNewlines)
        case (.create, "--username"), (.update, "--username"): request.username = try value(flag, inline).trimmingCharacters(in: .whitespacesAndNewlines)
        case (.create, "--url"), (.update, "--url"): request.uris.append(try normalizedURI(try value(flag, inline)))
        case (.update, "--remove-url"):
            let text = try value(flag, inline)
            guard let host = hostOf(text) else { throw GriphookError.usage("--remove-url \(text) is not a website address.") }
            request.removeHosts.append(host)
        default:
            throw GriphookError.usage(arg.hasPrefix("-") ? "Unknown option \(arg). \(help)" : "Unexpected argument \(arg). \(help)")
        }
        index += 1
    }

    guard let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw GriphookError.usage("griphook \(command.rawValue) needs -m REASON: one or two sentences on why, shown to the human.")
    }
    request.message = message.trimmingCharacters(in: .whitespacesAndNewlines)

    switch command {
    case .create:
        guard let name = request.name, !name.isEmpty else {
            throw GriphookError.usage("griphook create needs --name NAME for the new login.")
        }
        if request.username?.isEmpty == true { request.username = nil }
    case .delete:
        guard let item = request.item, !item.isEmpty else {
            throw GriphookError.usage("griphook delete needs --item ITEM: an item ID or exact name from `griphook search`.")
        }
        guard generatorArgs.isEmpty else {
            throw GriphookError.usage("griphook delete takes no password options. \(help)")
        }
        return request
    case .update:
        guard let item = request.item, !item.isEmpty else {
            throw GriphookError.usage("griphook update needs --item ITEM: an item ID or exact name from `griphook search`.")
        }
        if request.username?.isEmpty == true {
            throw GriphookError.usage("--username needs a value.")
        }
    }

    if let passwordFile {
        guard !generate, generatorArgs.isEmpty else {
            throw GriphookError.usage("Use either --password-file or generator options, not both.")
        }
        request.password = .supplied(try readSuppliedPassword(passwordFile, readFile: readFile))
    } else if generate || !generatorArgs.isEmpty {
        request.password = .generate(try GeneratorOptions(arguments: generatorArgs))
    } else if command == .create {
        throw GriphookError.usage("Say where the password comes from: --generate [OPTIONS] or --password-file FILE. \(help)")
    }
    if command == .update {
        if request.password == nil && request.username == nil && request.uris.isEmpty && request.removeHosts.isEmpty {
            throw GriphookError.usage("Nothing to change. Pass a new password (--generate or --password-file), --username, --url or --remove-url. \(help)")
        }
        if request.giveOld && request.password == nil {
            throw GriphookError.usage("--with-old needs a new password (--generate or --password-file).")
        }
    }
    return request
}

public func defaultReadPasswordFile(_ path: String) throws -> Data {
    if path == "-" { return FileHandle.standardInput.readDataToEndOfFile() }
    guard let data = FileManager.default.contents(atPath: path) else {
        throw GriphookError.usage("Cannot read --password-file \(path).")
    }
    return data
}

/// Reads the password and drops one trailing newline, which editors and `echo` add.
func readSuppliedPassword(_ path: String, readFile: (String) throws -> Data) throws -> String {
    var data = try readFile(path)
    defer { data.resetBytes(in: 0..<data.count) }
    guard var text = String(data: data, encoding: .utf8) else {
        throw GriphookError.usage("--password-file must hold UTF-8 text.")
    }
    if text.hasSuffix("\r\n") { text.removeLast(2) } else if text.hasSuffix("\n") { text.removeLast() }
    guard !text.isEmpty else { throw GriphookError.usage("--password-file \(path) is empty.") }
    guard text.count <= maxSuppliedPasswordLength, !text.contains("\n") else {
        throw GriphookError.usage("--password-file must hold one password on one line.")
    }
    return text
}

/// Adds https:// to a bare host so Bitwarden can match it.
func normalizedURI(_ text: String) throws -> String {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    let uri = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    guard hostOf(uri) != nil else { throw GriphookError.usage("--url \(text) is not a website address.") }
    return uri
}

extension VaultIndex {
    /// Turns a parsed request into the change the human approves.
    public func change(for command: WriteCommand, _ request: WriteRequest) throws -> VaultChange {
        switch command {
        case .create:
            guard let password = request.password else { throw GriphookError.usage("No password.") }
            let name = request.name ?? ""
            let username = request.username
            if let existing = items.first(where: {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
                    && ($0.username ?? "").caseInsensitiveCompare(username ?? "") == .orderedSame
            }) {
                throw GriphookError.usage("The vault already has \(itemLabel(existing)) (\(existing.id)). To change its password, run `griphook update --item \(existing.id)`.")
            }
            return .create(NewLogin(name: name, username: username, uris: request.uris, password: password))
        case .delete:
            return .delete(try resolve(request.item ?? ""))
        case .update:
            let item = try resolve(request.item ?? "")
            guard item.type == 1 else { throw GriphookError.usage("\(item.name) is not a login item, so it has no password, username or websites to change.") }
            var username = request.username
            if let wanted = username, wanted == (item.username ?? "") { username = nil }
            for host in request.removeHosts where !item.hosts.contains(host) {
                throw GriphookError.usage("\(item.name) has no website \(host). Its websites: \(item.hosts.isEmpty ? "none" : item.hosts.joined(separator: ", ")).")
            }
            let removed = Set(request.removeHosts)
            let kept = item.hosts.filter { !removed.contains($0) }
            var addURIs: [String] = []
            var added: [String] = []
            for uri in request.uris {
                guard let host = hostOf(uri), !kept.contains(host), !added.contains(host) else { continue }
                addURIs.append(uri)
                added.append(host)
            }
            let update = LoginUpdate(item: item, password: request.password, username: username,
                                     addURIs: addURIs, removeHosts: Array(removed.intersection(item.hosts)).sorted(), giveOld: request.giveOld)
            guard !update.changedParts.isEmpty else {
                throw GriphookError.usage("\(item.name) already has that username and those websites. Nothing to change.")
            }
            return .update(update)
        }
    }
}
