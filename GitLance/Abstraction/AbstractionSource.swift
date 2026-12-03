import Foundation

nonisolated struct AbstractionSource: Sendable {
    struct Token {
        enum Kind { case word, number, literal, symbol }
        let text: String
        let kind: Kind
        let line: Int
        let endLine: Int
        let column: Int
    }

    struct Block {
        let owner: String?
        let statements: [Range<Int>]
        let locals: Set<String>
    }

    struct Function {
        let name: String
        let owner: String?
        let line: Int
        let endLine: Int
        let parameters: [Parameter]?
        let resultAndEffects: [String]
        let isStatic: Bool
        let isPrivateHelper: Bool
        let body: Range<Int>
    }

    struct Parameter {
        let name: String
        let label: String?
        let type: [String]
    }

    struct Argument {
        let name: String
        let label: String?
    }

    let tokens: [Token]
    private(set) var blocks: [Block] = []
    private(set) var functions: [Function] = []
    private let syntax: SourceLanguage
    private let closing: [Int: Int]

    init(_ text: String, syntax: SourceLanguage) throws {
        self.syntax = syntax
        tokens = try Self.tokenize(text, syntax: syntax)
        var stack: [(String, Int)] = []
        var closing: [Int: Int] = [:]
        for (index, token) in tokens.enumerated() {
            switch token.text {
            case "(", "[", "{":
                stack.append((token.text, index))
            case ")", "]", "}":
                if let (open, start) = stack.last, Self.delimiters[open] == token.text {
                    stack.removeLast()
                    closing[start] = index
                }
            default: break
            }
        }
        self.closing = closing
        if syntax.usesIndentation {
            let statements = split(0..<tokens.count)
            try scanIndented(statements[...], owner: nil, locals: [], depth: 0)
        } else {
            try scan(0..<tokens.count, namespace: [], function: nil, locals: [], executable: syntax.script, depth: 0)
        }
    }

    private static let delimiters = ["(": ")", "[": "]", "{": "}"]
    private static let continuation = Set([".", "?.", ",", "=", "+", "-", "*", "/", "&&", "||", "??",
                                           "?", ":", "->", "=>", "==", "!=", "<=", ">=", "|", "&", "+=", "-="])
    private static let typeKeywords = Set(["class", "struct", "enum", "extension", "interface", "protocol",
                                           "actor", "record", "trait", "impl", "object", "namespace"])
    private static let controlKeywords = Set(["if", "else", "guard", "for", "while", "switch", "case", "catch",
                                              "try", "finally", "do", "when", "match", "loop", "using", "lock",
                                              "foreach", "defer", "synchronized", "with", "return", "throw", "yield"])
    private static let declaredFunctions = Set(["func", "fn", "fun", "function", "def"])
    private static let privateModifiers = Set(["private", "fileprivate"])
    private static let boundaryModifiers = Set(["override", "virtual", "abstract", "open", "public", "protected",
                                                "export", "extern", "explicit", "required", "operator", "internal"])
    private static let entryPoints = Set(["dispose", "disposeasync", "deinit", "finalize", "main", "makecoordinator",
                                          "makeview", "updateview", "dismantleview", "makensview", "updatensview",
                                          "dismantlensview", "makeuiview", "updateuiview", "dismantleuiview"])
    private static let boundarySuffixes = ["adapter", "bridge", "delegate", "proxy", "controller", "representable"]

    private static let lexers: [SourceLanguage: NSRegularExpression] = Dictionary(
        uniqueKeysWithValues: SourceLanguage.allCases.map { syntax in
            let comments: String = switch syntax {
            case .python, .ruby, .shell: #"[#][^\r\n]*"#
            case .lua: #"--\[\[[\s\S]*?(?:\]\]|\z)|--[^\r\n]*"#
            default: #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|\z)"#
            }
            let literal = ###"["]{3,}[\s\S]*?"{3,}|'''[\s\S]*?'''|(?<raw>\#+)"(?:[^"\r\n]|"(?!\k<raw>))*"\k<raw>|\$?@"(?:""|[^"])*"|\$?"(?:\\[\s\S]|[^"\\\r\n])*"|'(?:\\[\s\S]|[^'\\\r\n])*'|`(?:\\[\s\S]|[^`\\])*`"###
            let word = #"[\p{L}_$][\p{L}\p{M}\p{N}_$]*"#
            let number = #"(?:0[xXbBoO][0-9a-fA-F_]+|[0-9][0-9_]*(?:\.[0-9_]+)?(?:[eE][+-]?[0-9_]+)?)[a-zA-Z]*"#
            let symbol = #"===|!==|==|!=|<=|>=|&&|\|\||\?\?|\?\.|::|->|=>|\+\+|--|[+*/%&|^-]=|[^\s]"#
            let pattern = "(?:(" + comments + ")|(" + literal + ")|(" + word + ")|(" + number + ")|(" + symbol + ")|(\\R))"
            return (syntax, try! NSRegularExpression(pattern: pattern))
        })

    private static func tokenize(_ source: String, syntax: SourceLanguage) throws -> [Token] {
        guard let lexer = lexers[syntax] else { return [] }
        let text = source as NSString
        var line = 1
        var lineStart = 0
        var tokens: [Token] = []
        var cancelled = false
        lexer.enumerateMatches(in: source, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            if Task.isCancelled {
                cancelled = true
                stop.pointee = true
                return
            }
            guard let match else { return }
            if match.range(at: 7).location != NSNotFound {
                line += 1
                lineStart = NSMaxRange(match.range)
                return
            }
            let value = text.substring(with: match.range)
            let isComment = match.range(at: 1).location != NSNotFound
            let isLiteral = match.range(at: 2).location != NSNotFound
            let endLine = isComment || isLiteral ? line + value.count(where: \.isNewline) : line
            if !isComment {
                let kind: Token.Kind
                if isLiteral { kind = .literal }
                else if match.range(at: 4).location != NSNotFound { kind = .word }
                else if match.range(at: 5).location != NSNotFound { kind = .number }
                else { kind = .symbol }
                tokens.append(Token(text: value, kind: kind, line: line, endLine: endLine,
                                    column: match.range.location - lineStart))
            }
            if endLine != line {
                let trailing = value.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last?.utf16.count ?? 0
                lineStart = NSMaxRange(match.range) - trailing
            }
            line = endLine
        }
        if cancelled { throw CancellationError() }
        return tokens
    }

    private mutating func scanIndented(_ statements: ArraySlice<Range<Int>>, owner: String?,
                                       locals inherited: Set<String>, depth: Int) throws {
        try Task.checkCancellation()
        guard let first = statements.first, depth < 60 else { return }
        let indent = tokens[first.lowerBound].column
        var direct: [Range<Int>] = []
        var locals = inherited
        var index = statements.startIndex
        while index < statements.endIndex {
            let header = statements[index]
            let words = tokens[header]
            var end = index + 1
            while end < statements.endIndex, tokens[statements[end].lowerBound].column > indent { end += 1 }
            let keyword = header.first { ["def", "class"].contains(tokens[$0].text) }
            if let keyword, keyword + 1 < header.upperBound {
                let name = tokens[keyword + 1].text
                let symbol = [owner, name].compactMap { $0 }.joined(separator: ".")
                let parameters = header.first { tokens[$0].text == "(" }.flatMap { open in
                    closing[open].flatMap { self.parameters(in: (open + 1)..<$0) }
                }
                try scanIndented(statements[(index + 1)..<end], owner: symbol,
                                 locals: Set(parameters?.map(\.name) ?? []), depth: depth + 1)
            } else {
                direct.append(header)
                if words.count > 1, words[words.startIndex].kind == .word,
                   words[words.startIndex + 1].text == "=" { locals.insert(words[words.startIndex].text) }
                try scanIndented(statements[(index + 1)..<end], owner: owner, locals: locals, depth: depth + 1)
            }
            index = end
        }
        blocks.append(Block(owner: owner, statements: direct, locals: locals))
    }

    private mutating func scan(_ range: Range<Int>, namespace: [String], function: String?,
                               locals inherited: Set<String>, executable: Bool, depth: Int) throws {
        try Task.checkCancellation()
        guard !range.isEmpty, depth < 60 else { return }
        let statements = split(range)
        var locals = inherited
        if executable {
            for statement in statements {
                let start = statement.lowerBound
                if start + 1 < statement.upperBound, ["let", "var", "const"].contains(tokens[start].text),
                   tokens[start + 1].kind == .word {
                    locals.insert(tokens[start + 1].text)
                } else if syntax == .cSharp, start + 2 < statement.upperBound, tokens[start].kind == .word,
                          !Self.controlKeywords.contains(tokens[start].text), tokens[start + 1].kind == .word,
                          tokens[start + 2].text == "=" {
                    locals.insert(tokens[start + 1].text)
                }
            }
            blocks.append(Block(owner: function ?? namespace.last, statements: statements, locals: locals))
        }

        for statement in statements {
            var index = statement.lowerBound
            while index < statement.upperBound {
                if syntax == .cSharp, !executable, tokens[index].text == "=>",
                   let member = declaration(in: statement.lowerBound..<index, body: (index + 1)..<statement.upperBound,
                                            end: statement.upperBound - 1, namespace: namespace, executable: false) {
                    functions.append(member)
                    break
                }
                guard let end = closing[index], end < statement.upperBound else {
                    index += 1
                    continue
                }
                if tokens[index].text == "{" {
                    let header = statement.lowerBound..<index
                    let body = (index + 1)..<end
                    if let type = typeName(in: header), function == nil {
                        try scan(body, namespace: namespace + [type], function: nil,
                                 locals: [], executable: false, depth: depth + 1)
                    } else if let member = declaration(in: header, body: body, end: end, namespace: namespace, executable: executable) {
                        functions.append(member)
                        let name = (namespace + [member.name]).joined(separator: ".")
                        try scan(body, namespace: namespace, function: name,
                                 locals: locals.union(member.parameters?.map(\.name) ?? []), executable: true, depth: depth + 1)
                    } else if executable || isComputedProperty(header) {
                        try scan(body, namespace: namespace, function: function,
                                 locals: locals, executable: true, depth: depth + 1)
                    }
                }
                index = end + 1
            }
        }
    }

    private func split(_ range: Range<Int>, continuingFunctionHeaders: Bool = true) -> [Range<Int>] {
        var statements: [Range<Int>] = []
        var start = range.lowerBound
        var index = start
        while index < range.upperBound {
            let token = tokens[index]
            if token.text == ";" {
                if start < index { statements.append(start..<index) }
                index += 1
                start = index
                continue
            }
            if let end = closing[index], end < range.upperBound { index = end }
            index += 1
            if index == range.upperBound || (
                tokens[index - 1].endLine < tokens[index].line &&
                (!Self.continuation.contains(tokens[index - 1].text) ||
                    (syntax.usesIndentation && tokens[index - 1].text == ":")) &&
                !Self.continuation.contains(tokens[index].text) &&
                !["{", "else", "catch", "finally", "where"].contains(tokens[index].text) &&
                (continuingFunctionHeaders ? !expectsFunctionHeader(after: start..<index)
                 : !["async", "throws", "rethrows"].contains(tokens[index].text))
            ) {
                statements.append(start..<index)
                start = index
            }
        }
        return statements
    }

    private func expectsFunctionHeader(after range: Range<Int>) -> Bool {
        guard !syntax.usesIndentation, ![.ruby, .lua, .shell].contains(syntax), range.count < 80,
              !tokens[range].contains(where: { $0.text == "{" || $0.text == "=>" }) else { return false }
        return tokens[range].contains { Self.declaredFunctions.contains($0.text) }
    }

    private func typeName(in header: Range<Int>) -> String? {
        if tokens[header].contains(where: { $0.text == "=" }) { return nil }
        for index in header.dropLast() where Self.typeKeywords.contains(tokens[index].text) {
            let next = tokens[index + 1]
            if next.kind == .word, !Self.declaredFunctions.contains(next.text),
               !["var", "let", "subscript"].contains(next.text) { return next.text }
        }
        return nil
    }

    private func isComputedProperty(_ header: Range<Int>) -> Bool {
        syntax == .swift && tokens[header].contains { $0.text == "var" }
            && !tokens[header].contains { $0.text == "=" }
    }

    private func declaration(in header: Range<Int>, body: Range<Int>, end: Int,
                             namespace: [String], executable: Bool) -> Function? {
        let words = tokens[header].map(\.text)
        let nameIndex: Int
        if let keyword = header.first(where: { Self.declaredFunctions.contains(tokens[$0].text) }),
           keyword + 1 < header.upperBound, tokens[keyword + 1].kind == .word {
            nameIndex = keyword + 1
        } else if syntax == .go, let keyword = header.first(where: { tokens[$0].text == "func" }),
                  keyword + 1 < header.upperBound, tokens[keyword + 1].text == "(",
                  let receiver = closing[keyword + 1], receiver + 1 < header.upperBound,
                  tokens[receiver + 1].kind == .word {
            nameIndex = receiver + 1
        } else if syntax == .cFamily, let first = header.first, ["-", "+"].contains(tokens[first].text),
                  first + 1 < header.upperBound, tokens[first + 1].text == "(",
                  let returnType = closing[first + 1], returnType + 1 < header.upperBound,
                  tokens[returnType + 1].kind == .word {
            nameIndex = returnType + 1
        } else if syntax == .swift, let keyword = header.first(where: { ["init", "deinit", "subscript"].contains(tokens[$0].text) }),
                  !executable {
            nameIndex = keyword
        } else if !executable, syntax.infersBraceMethods,
                  let opening = header.first(where: { tokens[$0].text == "(" && closing[$0] != nil }),
                  opening > header.lowerBound, tokens[opening - 1].kind == .word,
                  !words.contains(where: { Self.controlKeywords.contains($0) || ["=", "new", "=>", "@"].contains($0) }) {
            nameIndex = opening - 1
        } else {
            return nil
        }
        let name = tokens[nameIndex].text
        let opening = (nameIndex + 1..<header.upperBound).first { tokens[$0].text == "(" }
        let parameters = opening.flatMap { open in
            closing[open].flatMap { close in
                close < header.upperBound ? self.parameters(in: (open + 1)..<close) : nil
            }
        }
        let lowerName = name.lowercased()
        let boundaryType = namespace.last?.lowercased() ?? ""
        let isPrivate = words.contains(where: Self.privateModifiers.contains)
        let hasBoundary = words.contains(where: Self.boundaryModifiers.contains)
            || words.contains("@") || Self.isLifecycleEntry(lowerName)
            || Self.boundarySuffixes.contains(where: boundaryType.hasSuffix)
        let resultAndEffects: [String]
        if syntax == .cSharp {
            let modifiers = Self.privateModifiers.union(Self.boundaryModifiers).union(["static", "async", "sealed"])
            resultAndEffects = tokens[header.lowerBound..<nameIndex].map(\.text)
                .filter { !modifiers.contains($0) } + (words.contains("async") ? ["async"] : [])
        } else if let opening, let close = closing[opening], close < header.upperBound {
            resultAndEffects = tokens[(close + 1)..<header.upperBound].map(\.text)
        } else {
            resultAndEffects = []
        }
        return Function(name: name, owner: namespace.isEmpty ? nil : namespace.joined(separator: "."),
                        line: tokens[nameIndex].line, endLine: tokens[end].endLine, parameters: parameters,
                        resultAndEffects: resultAndEffects, isStatic: words.contains("static") || words.contains("class"),
                        isPrivateHelper: isPrivate && !hasBoundary && !executable, body: body)
    }

    static func isLifecycleEntry(_ name: String) -> Bool {
        let lower = name.lowercased()
        return entryPoints.contains(lower) || lower.hasPrefix("dragging")
    }

    private func parameters(in range: Range<Int>) -> [Parameter]? {
        if range.isEmpty { return [] }
        var parameters: [Parameter] = []
        for part in commaSeparated(range) {
            let argument = tokens[part]
            guard !argument.contains(where: { ["=", "...", "&", "@", "inout", "ref", "out", "params"].contains($0.text) }) else { return nil }
            if let colon = argument.firstIndex(where: { $0.text == ":" }),
               [.swift, .kotlin, .rust, .python].contains(syntax), colon > argument.startIndex {
                let name = argument[colon - 1]
                guard name.kind == .word, name.text != "_" else { return nil }
                let label = syntax == .swift ? argument.first?.text : nil
                parameters.append(Parameter(name: name.text, label: label == "_" ? nil : label,
                                            type: argument[(colon + 1)...].map(\.text)))
            } else {
                let name = syntax == .python ? argument.first : argument.last
                guard let name, name.kind == .word, name.text != "_" else { return nil }
                parameters.append(Parameter(name: name.text, label: nil, type: argument.dropLast().map(\.text)))
            }
        }
        return parameters
    }

    private func commaSeparated(_ range: Range<Int>) -> [Range<Int>] {
        var parts: [Range<Int>] = []
        var start = range.lowerBound
        var index = start
        while index < range.upperBound {
            if tokens[index].text == "," {
                parts.append(start..<index)
                start = index + 1
            } else if let end = closing[index], end < range.upperBound {
                index = end
            }
            index += 1
        }
        if start < range.upperBound { parts.append(start..<range.upperBound) }
        return parts
    }

    func labelsMatch(_ arguments: [Argument], parameters: [Parameter]) -> Bool {
        zip(arguments, parameters).allSatisfy { argument, parameter in
            if syntax == .cSharp { return argument.label == nil || argument.label == parameter.name }
            return argument.label == parameter.label
        }
    }

    func singleCall(in body: Range<Int>) -> (name: String, arguments: [Argument])? {
        var index = body.lowerBound
        if !body.isEmpty, tokens[index].text == "return" { index += 1 }
        if index + 2 < body.upperBound, ["self", "this"].contains(tokens[index].text), tokens[index + 1].text == "." {
            index += 2
        }
        guard index + 1 < body.upperBound, tokens[index].kind == .word, tokens[index + 1].text == "(",
              let end = closing[index + 1], end + 1 == body.upperBound
                || (end + 2 == body.upperBound && tokens[end + 1].text == ";") else { return nil }
        var arguments: [Argument] = []
        for part in commaSeparated((index + 2)..<end) {
            let labeled = part.count == 3 && tokens[part.lowerBound + 1].text == ":"
            let value = labeled ? part.lowerBound + 2 : part.lowerBound
            guard part.count == (labeled ? 3 : 1), tokens[value].kind == .word,
                  !["true", "false", "nil", "null"].contains(tokens[value].text) else { return nil }
            arguments.append(Argument(name: tokens[value].text, label: labeled ? tokens[part.lowerBound].text : nil))
        }
        return (tokens[index].text, arguments)
    }

    func swiftTypeDependencies() throws -> SwiftDependencyGraph.Source {
        var source = SwiftDependencyGraph.Source()
        try collectSwiftDeclarations(in: tokens.indices, owner: [], shadowed: [], depth: 0, source: &source)
        return source
    }

    private func collectSwiftDeclarations(in range: Range<Int>, owner: [String], shadowed: Set<String>,
                                          depth: Int, source: inout SwiftDependencyGraph.Source) throws {
        guard depth < 60 else { return }
        for statement in split(range, continuingFunctionHeaders: false) {
            try Task.checkCancellation()
            let declaration = swiftDeclarationTokens(in: statement)
            guard let start = declaration.first, let last = declaration.last else { continue }
            let keyword = tokens[start].text
            let header = start..<(declaration.first { tokens[$0].text == "{" } ?? statement.upperBound)
            let headerTokens = declaration.prefix { header.contains($0) }
            let nameIndex = start + 1
            if keyword == "import", owner.isEmpty, last == nameIndex, tokens[nameIndex].kind == .word {
                source.imports.insert(tokens[nameIndex].text)
            } else if ["class", "struct", "enum", "protocol", "actor", "extension", "typealias", "associatedtype"].contains(keyword),
                      nameIndex < header.upperBound, tokens[nameIndex].kind == .word {
                let name = swiftQualifiedName(from: nameIndex, through: header.upperBound)
                let isExtension = keyword == "extension"
                let qualified = isExtension ? name.parts : owner + name.parts
                let generic = swiftGenericParameters(after: name.end, through: header.upperBound)
                let hidden = shadowed.union(generic)
                if !generic.isEmpty { source.typeParameters[qualified, default: []].formUnion(generic) }
                if isExtension {
                    source.references.append(.init(parts: name.parts, owner: owner, line: tokens[nameIndex].line))
                } else if keyword == "associatedtype" {
                    source.typeParameters[owner, default: []].insert(name.parts[0])
                } else {
                    source.declarations.insert(qualified.joined(separator: "."))
                }
                if let separator = headerTokens.first(where: { [":", "="].contains(tokens[$0].text) }) {
                    let end = headerTokens.first { $0 > separator && tokens[$0].text == "where" } ?? header.upperBound
                    collectSwiftTypeReferences(in: (separator + 1)..<end, owner: qualified, shadowed: hidden, source: &source)
                }
                if keyword != "typealias", let end = closing[header.upperBound], end < statement.upperBound {
                    try collectSwiftDeclarations(in: (header.upperBound + 1)..<end, owner: qualified, shadowed: hidden,
                                                 depth: depth + 1, source: &source)
                }
            } else if ["func", "init", "subscript"].contains(keyword),
                      let open = headerTokens.first(where: { tokens[$0].text == "(" }),
                      let close = closing[open], close < header.upperBound {
                let hidden = shadowed.union(swiftGenericParameters(after: keyword == "func" ? nameIndex + 1 : nameIndex,
                                                                  through: open))
                for parameter in swiftTopLevelParts(in: (open + 1)..<close) {
                    let parts = swiftTopLevelIndices(in: parameter)
                    guard let colon = parts.first(where: { tokens[$0].text == ":" }) else { continue }
                    let end = parts.first { $0 > colon && tokens[$0].text == "=" } ?? parameter.upperBound
                    collectSwiftTypeReferences(in: (colon + 1)..<end, owner: owner, shadowed: hidden, source: &source)
                }
                if let arrow = headerTokens.first(where: { $0 > close && tokens[$0].text == "->" }) {
                    let end = headerTokens.first { $0 > arrow && tokens[$0].text == "where" } ?? header.upperBound
                    collectSwiftTypeReferences(in: (arrow + 1)..<end, owner: owner, shadowed: hidden, source: &source)
                }
            } else if ["let", "var"].contains(keyword), nameIndex < header.upperBound,
                      tokens[nameIndex].kind == .word, nameIndex + 1 < header.upperBound,
                      tokens[nameIndex + 1].text == ":" {
                let end = headerTokens.first { $0 > nameIndex + 1 && ["=", ","].contains(tokens[$0].text) } ?? header.upperBound
                collectSwiftTypeReferences(in: (nameIndex + 2)..<end, owner: owner, shadowed: shadowed, source: &source)
            } else if keyword == "case", !owner.isEmpty {
                for open in headerTokens where tokens[open].text == "(" && tokens[open - 1].kind == .word {
                    guard let close = closing[open], close < header.upperBound else { continue }
                    collectSwiftTypeReferences(in: open..<(close + 1),
                                               owner: owner, shadowed: shadowed, source: &source)
                }
            }
        }
    }

    private static let swiftDeclarationKeywords: Set<String> = [
        "import", "class", "struct", "enum", "protocol", "actor", "extension", "typealias", "associatedtype",
        "func", "init", "subscript", "let", "var", "deinit", "case", "macro"
    ]

    private func swiftDeclarationTokens(in range: Range<Int>) -> [Int] {
        var indices = swiftTopLevelIndices(in: range)
        if let keyword = indices.firstIndex(where: {
            guard Self.swiftDeclarationKeywords.contains(tokens[$0].text) else { return false }
            let previous = $0 > range.lowerBound ? tokens[$0 - 1].text : ""
            let next = $0 + 1 < range.upperBound ? tokens[$0 + 1].text : ""
            return previous != "@" && previous != "."
                && !(tokens[$0].text == "class" && ["func", "var", "subscript"].contains(next))
        }) {
            indices.removeFirst(keyword)
        }
        return indices
    }

    private func swiftTopLevelIndices(in range: Range<Int>) -> [Int] {
        var indices: [Int] = []
        var index = range.lowerBound
        var angles = 0
        while index < range.upperBound {
            if angles == 0 { indices.append(index) }
            if let end = closing[index], end < range.upperBound {
                index = end
            } else if tokens[index].text == "<" {
                angles += 1
            } else if angles > 0, tokens[index].text == ">" {
                angles -= 1
            }
            index += 1
        }
        return indices
    }

    private func swiftTopLevelParts(in range: Range<Int>) -> [Range<Int>] {
        var start = range.lowerBound
        var parts: [Range<Int>] = []
        for comma in swiftTopLevelIndices(in: range) where tokens[comma].text == "," {
            parts.append(start..<comma)
            start = comma + 1
        }
        if start < range.upperBound { parts.append(start..<range.upperBound) }
        return parts
    }

    private func swiftGenericParameters(after start: Int, through end: Int) -> Set<String> {
        guard start < end, tokens[start].text == "<" else { return [] }
        var depth = 0
        var names: Set<String> = []
        for index in start..<end {
            switch tokens[index].text {
            case "<": depth += 1
            case ">":
                depth -= 1
                if depth == 0 { return names }
            default:
                if depth == 1, ["<", ",", "each"].contains(tokens[index - 1].text), tokens[index].kind == .word,
                   tokens[index].text != "each" {
                    names.insert(tokens[index].text)
                }
            }
        }
        return names
    }

    private func swiftQualifiedName(from start: Int, through end: Int) -> (parts: [String], end: Int) {
        var parts = [tokens[start].text]
        var index = start + 1
        while index + 1 < end, tokens[index].text == ".", tokens[index + 1].kind == .word {
            parts.append(tokens[index + 1].text)
            index += 2
        }
        return (parts, index)
    }

    private static let swiftTypeModifiers: Set<String> = [
        "Self", "Any", "AnyObject", "some", "any", "inout", "borrowing", "consuming", "sending", "isolated",
        "nonisolated", "async", "throws", "rethrows", "repeat", "each", "Type", "Protocol"
    ]

    private func collectSwiftTypeReferences(in range: Range<Int>, owner: [String], shadowed: Set<String>,
                                             source: inout SwiftDependencyGraph.Source) {
        var index = range.lowerBound
        while index < range.upperBound {
            let token = tokens[index]
            guard token.kind == .word else { index += 1; continue }
            let previous = index > range.lowerBound ? tokens[index - 1].text : ""
            let name = swiftQualifiedName(from: index, through: range.upperBound)
            let next = name.end < range.upperBound ? tokens[name.end].text : ""
            if previous == "@", next == "(", let end = closing[name.end], end < range.upperBound {
                index = end + 1
                continue
            }
            index = name.end
            guard previous != "@", previous != ".", !Self.swiftTypeModifiers.contains(token.text),
                  !shadowed.contains(token.text),
                  !(next == ":" && (previous == "(" || previous == ",")) else { continue }
            var parts = name.parts
            if parts.count > 1, let suffix = parts.last, ["Type", "Protocol"].contains(suffix) { parts.removeLast() }
            source.references.append(.init(parts: parts, owner: owner, line: token.line))
        }
    }
}
