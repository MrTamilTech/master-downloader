import Foundation

/// Minimal option parser: `--name value`, `--name=value`, boolean flags, short aliases,
/// options that take an *optional* value (`--audio [mp3]`), and `--` to end options.
struct ArgSpec {
    var valued: Set<String> = []
    /// Valued options that may be given several times (`--clip a-b --clip c-d`); read with `args.list(_:)`.
    var repeated: Set<String> = []
    var flags: Set<String> = []
    /// Option → accepted optional values (consumed only if the next token is one of them).
    var optionalValued: [String: Set<String>] = [:]
    var aliases: [String: String] = [:]
}

struct ParsedArgs {
    var positionals: [String] = []
    var values: [String: String] = [:]
    var lists: [String: [String]] = [:]
    var flags: Set<String> = []

    func has(_ flag: String) -> Bool { flags.contains(flag) || values[flag] != nil || lists[flag] != nil }
    func list(_ name: String) -> [String] { lists[name] ?? [] }
    subscript(_ name: String) -> String? { values[name] }
}

enum ArgParser {
    static func parse(_ args: [String], _ spec: ArgSpec, command: String) throws -> ParsedArgs {
        var out = ParsedArgs()
        var i = 0
        var endOfOptions = false
        while i < args.count {
            let a = args[i]
            i += 1
            if endOfOptions || !a.hasPrefix("-") || a == "-" || isNumberLike(a) {
                out.positionals.append(a)
                continue
            }
            if a == "--" { endOfOptions = true; continue }

            var name: String
            var inline: String?
            if a.hasPrefix("--") {
                let body = String(a.dropFirst(2))
                if let eq = body.firstIndex(of: "=") {
                    name = String(body[..<eq])
                    inline = String(body[body.index(after: eq)...])
                } else {
                    name = body
                }
            } else {
                name = String(a.dropFirst())
            }
            if let canonical = spec.aliases[name] { name = canonical }

            if spec.flags.contains(name) {
                if let inline, let b = JSON.string(inline).bool, !b { continue }
                out.flags.insert(name)
            } else if spec.valued.contains(name) || spec.repeated.contains(name) {
                var value = inline
                if value == nil {
                    guard i < args.count else { throw CLIError.usage("--\(name) needs a value (see `masterdl \(command) --help`)") }
                    value = args[i]
                    i += 1
                }
                if spec.repeated.contains(name) { out.lists[name, default: []].append(value!) } else { out.values[name] = value }
            } else if let accepted = spec.optionalValued[name] {
                if let inline {
                    out.values[name] = inline
                } else if i < args.count, accepted.contains(args[i].lowercased()) {
                    out.values[name] = args[i].lowercased()
                    i += 1
                } else {
                    out.flags.insert(name)
                }
            } else {
                let known = spec.flags.union(spec.valued).union(spec.repeated).union(spec.optionalValued.keys)
                let hint = known.first(where: { $0.hasPrefix(name) || name.hasPrefix($0) }).map { " Did you mean --\($0)?" } ?? ""
                throw CLIError.usage("Unknown option \(a) for `masterdl \(command)`.\(hint) See `masterdl \(command) --help`.")
            }
        }
        return out
    }

    private static func isNumberLike(_ s: String) -> Bool {
        // allow "-5" style positionals? Only plain negative numbers.
        s.count > 1 && Double(s) != nil
    }
}
