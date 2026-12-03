import Foundation

nonisolated enum SourceHighlight {
    struct Token: Equatable, Sendable {
        let kind: Kind
        let range: NSRange
    }

    enum Kind: String, Sendable {
        case comment, string, keyword, number, constant, type, function, property
        case attribute, variable, operatorSymbol, tag
    }

    private static let identifier = #"\b[\p{L}_]\w*"#
    private static let doubleQuoted = #""(?:\\[^\r\n]|[^"\\\r\n])*+""#
    private static let singleQuoted = #"'(?:\\[^\r\n]|[^'\\\r\n])*+'"#
    private static let number = #"\b(?:0[xX][\da-fA-F_]+|0[bB][01_]+|0[oO][0-7_]+|\d[\d_]*(?:\.\d[\d_]*)?(?:[eE][+-]?\d[\d_]*)?)\b"#
    private static let markupAttributeName = #"[\w:.-]+"#
    private static let markupAttributeValue = #""[^"]*"|'[^']*'|[^\s"'=<>\x60]+"#
    private static let markupAttributes = try? NSRegularExpression(
        pattern: #"\s+("# + markupAttributeName + #")(?:\s*=\s*("# + markupAttributeValue + #"))?"#
    )

    static func tokens(in text: String, fileName: String) -> [Token] {
        guard let syntax = Syntax(fileName: fileName) else { return [] }
        let rules = syntax.rules.filter { !$0.pattern.isEmpty }
        let pattern = rules.map { "(?<\($0.kind.rawValue)>\($0.pattern))" }.joined(separator: "|")
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }

        // Matching in one pass keeps strings and comments from being recolored.
        var tokens: [Token] = []
        expression.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            if Task.isCancelled {
                stop.pointee = true
                return
            }
            guard let match else { return }
            for rule in rules {
                let range = match.range(withName: rule.kind.rawValue)
                guard range.location != NSNotFound else { continue }
                if rule.kind == .tag {
                    appendMarkupTokens(in: text, range: range, to: &tokens)
                } else {
                    tokens.append(Token(kind: rule.kind, range: range))
                }
                break
            }
        }
        return tokens
    }

    private static func appendMarkupTokens(in text: String, range: NSRange, to tokens: inout [Token]) {
        var offset = range.location
        for match in markupAttributes?.matches(in: text, range: range) ?? [] {
            let name = match.range(at: 1)
            tokens.append(Token(kind: .tag, range: NSRange(location: offset, length: name.location - offset)))
            tokens.append(Token(kind: .attribute, range: name))
            offset = NSMaxRange(name)
            let value = match.range(at: 2)
            if value.location != NSNotFound {
                tokens.append(Token(kind: .tag, range: NSRange(location: offset, length: value.location - offset)))
                tokens.append(Token(kind: .string, range: value))
                offset = NSMaxRange(value)
            }
        }
        tokens.append(Token(kind: .tag, range: NSRange(location: offset, length: NSMaxRange(range) - offset)))
    }

    private static func wordPattern(_ words: String) -> String {
        guard !words.isEmpty else { return "" }
        return #"\b(?:"# + words.split(separator: " ").joined(separator: "|") + #")\b"#
    }

    private struct Syntax {
        private static let slashComments = #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
        private static let hashComments = #"#[^\r\n]*"#
        private static let tripleDoubleQuotes = #""""[\s\S]*?(?:"""|\z)"#
        private static let backticks = #"`(?:\\[\s\S]|[^`\\])*+(?:`|\z)"#

        var comments = ""
        var keywords = ""
        var constants = ""
        var builtInTypes = ""
        var attributes = ""
        var variables = ""
        var properties: [String] = []
        var strings = [doubleQuoted, singleQuoted]
        var tags = ""
        var numbers = number
        var isCode = true

        var rules: [(kind: Kind, pattern: String)] {
            let common: [(kind: Kind, pattern: String)] = [
                (.comment, comments),
                (.tag, tags),
                (.attribute, attributes),
                (.variable, variables),
                (.keyword, wordPattern(keywords)),
                (.constant, wordPattern(constants)),
            ]
            let quoted = strings.joined(separator: "|")
            guard isCode else {
                return common + [(.property, properties.joined(separator: "|")), (.string, quoted), (.number, numbers)]
            }
            let types = [wordPattern(builtInTypes), #"\b\p{Lu}\w*"#].filter { !$0.isEmpty }
            let members = properties + [#"(?<=\.)"# + identifier]
            return common + [
                (.string, quoted),
                (.number, numbers),
                (.type, types.joined(separator: "|")),
                (.function, identifier + #"(?=\s*(?:<[^<>\r\n]+>\s*)?\()"#),
                (.property, members.joined(separator: "|")),
                (.operatorSymbol, #"[+*/%=&|^!~<>?\-]"#),
            ]
        }

        init?(fileName: String) {
            let name = (fileName as NSString).lastPathComponent.lowercased()
            let fileExtension = switch name {
            case ".bashrc", ".bash_profile", ".profile", ".zprofile", ".zshrc": "sh"
            case "gemfile", "rakefile": "rb"
            default: (name as NSString).pathExtension
            }
            switch fileExtension {
            case "swift", "swiftinterface":
                comments = Self.slashComments
                keywords = "actor any as associatedtype async await borrowing break case catch class consuming continue convenience copy defer deinit didSet discard do dynamic each else enum extension fallthrough fileprivate final for func guard if import in indirect infix init inout internal is isolated lazy let mutating nonisolated nonmutating open operator override package postfix precedencegroup prefix private protocol public repeat required rethrows return self Self sending some static struct subscript super switch throw throws try typealias unowned var weak where while willSet"
                attributes = #"[@#][\p{L}_]\w*"#
                variables = #"\$\d+\b"#
                constants = "true false nil"
                properties = [identifier + #"(?=[ \t]*:(?!:))"#]
                strings = [
                    #"(?<rawHashes>#+)"""[\s\S]*?(?:"""\k<rawHashes>|\z)|(?<hashes>#+)"[^\r\n]*?"\k<hashes>"#,
                    Self.tripleDoubleQuotes, doubleQuoted,
                ]
            case "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "m", "mm", "java", "kt", "cs", "go", "rs":
                comments = Self.slashComments
                if fileExtension == "java" || fileExtension == "kt" {
                    strings.insert(Self.tripleDoubleQuotes, at: 0)
                } else if fileExtension == "go" {
                    strings.insert(Self.backticks, at: 0)
                }
                keywords = "abstract as async await auto break case catch class const continue default defer delete do else enum export extern final fn for foreach func goto if impl implements import inline interface let match mod namespace new operator override package private protected public return signed sizeof static struct super switch template this throw throws trait try type typedef union unsigned use using var virtual volatile while"
                builtInTypes = "bool byte char double float int long short string void"
                if fileExtension == "go" {
                    builtInTypes += " any comparable complex64 complex128 error float32 float64 int8 int16 int32 int64 rune uint uint8 uint16 uint32 uint64 uintptr"
                    keywords += " chan fallthrough go map range select"
                    constants = "true false nil iota"
                } else {
                    constants = "true false null NULL nil nullptr"
                }
                attributes = #"[@#][A-Za-z_]\w*"#
            case "js", "jsx", "ts", "tsx", "mjs", "cjs", "mts", "cts":
                comments = Self.slashComments
                keywords = "abstract as async await break case catch class const continue debugger declare default delete do else enum export extends finally for from function if implements import in instanceof interface keyof let namespace new of private protected public readonly return satisfies static super switch this throw try type typeof var void while with yield"
                constants = "true false null undefined NaN Infinity"
                builtInTypes = "any bigint boolean never number object string symbol unknown"
                attributes = #"@[A-Za-z_]\w*"#
                properties = [identifier + #"(?=[ \t]*:(?!:))"#]
                strings.insert(Self.backticks, at: 0)
            case "py", "pyi":
                comments = Self.hashComments
                keywords = "and as assert async await break case class continue def del elif else except finally for from global if import in is lambda match nonlocal not or pass raise return try while with yield"
                constants = "True False None NotImplemented Ellipsis"
                builtInTypes = "bool bytearray bytes complex dict float frozenset int list memoryview object range set str tuple type"
                attributes = #"(?m)^[ \t]*@[\p{L}_][\w.]*"#
                let prefix = #"(?:(?<!\w)(?i:br|rb|fr|rf|tr|rt|[rubft]))?"#
                strings = [Self.tripleDoubleQuotes, #"'''[\s\S]*?(?:'''|\z)"#, doubleQuoted, singleQuoted]
                    .map { prefix + $0 }
            case "sh", "bash", "zsh", "rb":
                comments = Self.hashComments
                keywords = "alias begin break case class def do done elif else end ensure esac export fi for function if in local module next rescue return set then unless unset until when while"
                constants = "true false nil null"
                variables = #"\$\{[^\r\n}]*\}|\$[A-Za-z_]\w*|\$[\d@*#?$!\-]"#
                strings.insert(Self.backticks, at: 0)
            case "yaml", "yml", "toml":
                isCode = false
                comments = fileExtension == "toml" ? Self.hashComments : #"(?<!\S)#[^\r\n]*"#
                constants = "true false null"
                let separator = fileExtension == "toml" ? #"(?=[ \t]*=)"# : #"(?=[ \t]*:(?=[ \t\r\n]|\z))"#
                properties = [doubleQuoted, singleQuoted, #"\b[\w-]+"#].map { $0 + separator }
                if fileExtension == "toml" {
                    strings = [Self.tripleDoubleQuotes, #"'''[\s\S]*?(?:'''|\z)"#] + strings
                }
            case "json", "jsonc", "xcproj", "pbxproj":
                isCode = false
                if fileExtension != "json" { comments = Self.slashComments }
                constants = "true false null"
                strings = [doubleQuoted]
                if fileExtension == "xcproj" || fileExtension == "pbxproj" {
                    let separator = #"(?=[ \t]*=)"#
                    properties = [doubleQuoted + separator, identifier + separator]
                } else {
                    properties = [doubleQuoted + #"(?=\s*:)"#]
                }
            case "html", "htm", "xml", "plist", "svg", "xib", "storyboard":
                isCode = false
                comments = #"<!--[\s\S]*?(?:-->|\z)"#
                tags = #"<[/?!]?[\p{L}_][\w:.-]*+(?:\s+"# + markupAttributeName
                    + #"(?:\s*=\s*(?:"# + markupAttributeValue + #"))?+)*+\s*[/\?]?>|&(?:\w+|#\w+);"#
                strings = [#"<!\[CDATA\[[\s\S]*?(?:\]\]>|\z)"#]
                numbers = ""
            case "css", "scss", "less":
                isCode = false
                comments = fileExtension == "css" ? #"/\*[\s\S]*?(?:\*/|\z)"# : Self.slashComments
                attributes = #"@[A-Za-z][\w-]*|!important\b"#
                properties = [#"(?<![\w.#:-])-?[A-Za-z_-][\w-]*(?=[ \t]*:[ \t]*(?:[^;{}\r\n]*[;}]))"#]
                variables = #"\$[A-Za-z_][\w-]*"#
                numbers = #"(?:\b\d+(?:\.\d+)?|(?<!\w)\.\d+)(?:%|[A-Za-z]+)?|#[\da-fA-F]{3,8}\b(?=[ \t]*[;})])"#
            default:
                return nil
            }
        }
    }
}
