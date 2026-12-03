import Foundation

nonisolated struct SourceStructure: Sendable {
    struct Occurrence: Encodable, Sendable {
        let path: String
        let startLine: Int
        let endLine: Int
        let symbol: String?
        let component: String
        let preview: String
        let additionalStatementLine: Int?
    }

    struct Forwarder: Encodable, Sendable {
        let location: SourceLocation
        let function: Occurrence
        let target: Occurrence
        let name: String
        let callee: String
        let callSites: [SourceLocation]
    }

    struct Repetition: Encodable, Sendable {
        enum Priority: String, Encodable, Sendable {
            case high, medium, low
        }

        enum Match: String, Encodable, Sendable {
            case sameTokens, renamedLocals, oneExtraStatement
        }

        let occurrences: [Occurrence]
        let priority: Priority
        let match: Match
        let matchingStatements: Int
        let matchingTokens: Int
        let sharedOperations: [String]
        let scope: AbstractionScope.Kind
        let release: String?
        let coChangingCommits: Int?
        let strongestCoChange: AbstractionHistory.CoChange?
        let frameworkEntryPoints: Int
    }

    private struct Domain: Hashable, Sendable {
        let syntax: SourceLanguage
        let kind: AbstractionScope.Kind
        let release: String?
    }

    private struct Statement: Sendable {
        let shape: Int
        let tokenCount: Int
        let weight: Int
        let startsWithControl: Bool
        let operations: [String]
        let locals: [String]
        let startLine: Int
        let endLine: Int
    }

    private struct Block: Sendable {
        let file: Int
        let symbol: String?
        let statements: [Statement]
    }

    private struct File: Sendable {
        let path: String
        let component: String
        let lines: [Substring]

        func occurrence(start: Int, end: Int, symbol: String?, extra: Int? = nil) -> Occurrence {
            let preview = lines.dropFirst(start - 1).prefix(min(end - start + 1, 12))
                .map { String($0.prefix(200)) }.joined(separator: "\n")
            return Occurrence(path: path, startLine: start, endLine: end, symbol: symbol,
                              component: component, preview: preview, additionalStatementLine: extra)
        }
    }

    private struct Seed: Hashable, Sendable {
        let domain: Domain
        let first: Int
        let second: Int
    }

    private struct Span: Hashable, Sendable {
        let block: Int
        let start: Int
        let end: Int
        var gap: Int? = nil

        var indices: [Int] { (start...end).filter { $0 != gap } }
    }

    private struct Group: Hashable, Sendable {
        let domain: Domain
        let shapes: [Int]
        let bindings: [Int]
    }

    private struct Ranked: Sendable {
        let rank: Int
        let group: Group
        let report: Repetition
    }

    private struct Footprint: Sendable {
        let index: Int
        let start: Int
        let end: Int
    }

    private(set) var forwarders: [Forwarder] = []
    private(set) var repetitions: [Repetition] = []
    private(set) var omittedRepeatedSeeds = 0
    private(set) var swiftDependencies: SwiftDependencyGraph.Report?
    private var swiftFiles: [SwiftDependencyGraph.File] = []
    private var files: [File] = []
    private var blocks: [Block] = []
    private var seeds: [Seed: [Span]] = [:]
    private var compactTransitions: [Group: Set<Span>] = [:]
    private var tokenIDs: [String: Int] = [:]
    private var statementIDs: [[Int]: Int] = [:]
    private static let maxSeedOccurrences = 48
    private static let maxAlignedStatements = 48
    private static let controlOperations: Set<String> = ["if", "guard", "switch", "catch", "throw", "for", "while"]
    private static let operations = Set(["if", "else", "guard", "switch", "match", "case", "catch", "throw",
                                         "try", "for", "while", "defer", "return", "await", "=", "+=", "-=",
                                         "*", "/", "+", "-", "??", "&&", "||", "<", ">", "==", "!=", ">=", "<="])
    private static let nonCalls = Set(["if", "else", "switch", "while", "for", "return", "throw", "try", "catch",
                                       "guard", "using", "lock", "with", "match", "when", "assert", "precondition"])
    private static let declarations = Set(["import", "package", "namespace", "class", "struct", "enum", "extension",
                                           "protocol", "interface", "func", "fn", "fun", "function", "def", "typealias"])

    mutating func measure(_ source: String, path: String, scope: AbstractionScope, syntax: SourceLanguage,
                          swiftPackageRoots: Set<String> = []) throws {
        let parsed = try AbstractionSource(source, syntax: syntax)
        let file = File(path: path, component: scope.component,
                        lines: source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline))
        let fileIndex = files.count
        files.append(file)
        if scope.kind == .production, scope.release == nil {
            recordForwarders(parsed, file: file)
            if syntax == .swift {
                let module = SwiftDependencyGraph.Module(path: path, component: scope.component, packageRoots: swiftPackageRoots)
                swiftFiles.append(.init(path: path, module: module, source: try parsed.swiftTypeDependencies()))
            }
        }
        let domain = Domain(syntax: syntax, kind: scope.kind, release: scope.release)
        for block in parsed.blocks where block.statements.count >= 2 {
            try Task.checkCancellation()
            let statements = block.statements.map { statement(in: parsed.tokens, range: $0, locals: block.locals) }
            let blockIndex = blocks.count
            blocks.append(Block(file: fileIndex, symbol: block.owner, statements: statements))
            for (index, range) in block.statements.dropLast(2).enumerated()
            where ["guard", "if"].contains(parsed.tokens[range.lowerBound].text) {
                guard Self.isGuardedStateTransition(check: parsed.tokens[range],
                                                    write: parsed.tokens[block.statements[index + 1]],
                                                    notification: parsed.tokens[block.statements[index + 2]]) else { continue }
                let span = Span(block: blockIndex, start: index, end: index + 2)
                compactTransitions[group(for: span, in: domain), default: []].insert(span)
            }
            for index in 0..<(statements.count - 1) {
                let first = statements[index]
                guard first.weight > 0 else { continue }
                for end in (index + 1)..<min(statements.count, index + 3) {
                    let second = statements[end]
                    let gap = end == index + 2 ? index + 1 : nil
                    let minimumSeedTokens = gap == nil ? 14 : 16
                    guard second.weight > 0, first.tokenCount + second.tokenCount >= minimumSeedTokens,
                          first.weight + second.weight >= 4 else { continue }
                    if let gap, statements[gap].shape == first.shape || statements[gap].shape == second.shape { continue }
                    let seed = Seed(domain: domain, first: first.shape, second: second.shape)
                    if seeds[seed, default: []].count <= Self.maxSeedOccurrences {
                        seeds[seed, default: []].append(Span(block: blockIndex, start: index, end: end, gap: gap))
                    }
                }
            }
        }
    }

    private static func isGuardedStateTransition(check: ArraySlice<AbstractionSource.Token>,
                                                 write: ArraySlice<AbstractionSource.Token>,
                                                 notification: ArraySlice<AbstractionSource.Token>) -> Bool {
        guard (3...7).contains(write.count), (4...8).contains(notification.count),
              let value = write.last, value.kind == .word, write[write.endIndex - 2].text == "=",
              notification.suffix(3).map(\.text) == ["(", value.text, ")"] else { return false }
        let state = write.dropLast(2)
        guard isMemberPath(state), isMemberPath(notification.dropLast(3)) else { return false }

        var condition = check.dropFirst().map(\.text)
        if condition.suffix(4).elementsEqual(["{", "return", ";", "}"]) {
            condition.remove(at: condition.count - 2)
        }
        guard condition.suffix(3).elementsEqual(["{", "return", "}"]) else { return false }
        condition.removeLast(3)

        let comparison: String
        if check.first?.text == "guard" {
            guard condition.last == "else" else { return false }
            condition.removeLast()
            comparison = "!="
        } else {
            if condition.first == "(", condition.last == ")" {
                condition = Array(condition.dropFirst().dropLast())
            }
            comparison = "=="
        }

        let statePath = state.map(\.text)
        guard statePath != [value.text] else { return false }
        return condition == statePath + [comparison, value.text] || condition == [value.text, comparison] + statePath
    }

    private static func isMemberPath(_ tokens: ArraySlice<AbstractionSource.Token>) -> Bool {
        tokens.count % 2 == 1 && tokens.enumerated().allSatisfy {
            $0.offset.isMultiple(of: 2) ? $0.element.kind == .word : $0.element.text == "."
        }
    }

    private mutating func statement(in tokens: [AbstractionSource.Token], range: Range<Int>, locals: Set<String>) -> Statement {
        var normalized: [Int] = []
        var names: [String] = []
        var localIDs: [String: Int] = [:]
        var operations: Set<String> = []
        var weight = 0
        let firstToken = tokens[range.lowerBound].text
        let dataOnly = range.count > 320 || Self.declarations.contains(firstToken)
        if !dataOnly {
            for index in range {
                let token = tokens[index]
                let previous = index > range.lowerBound ? tokens[index - 1].text : ""
                let next = index + 1 < range.upperBound ? tokens[index + 1].text : ""
                let member = [".", "?.", "::", "->"].contains(previous)
                let argumentLabel = next == ":" && ["(", ","].contains(previous)
                if token.kind == .word, locals.contains(token.text), !member, !argumentLabel, next != "(" {
                    let id = localIDs[token.text] ?? -(names.count + 1)
                    if localIDs.updateValue(id, forKey: token.text) == nil { names.append(token.text) }
                    normalized.append(id)
                } else {
                    normalized.append(id(for: token.text))
                }
                if Self.operations.contains(token.text) {
                    weight += 1
                    if token.kind == .word { operations.insert(token.text) }
                }
                if token.kind == .word, (next == "(" && !Self.nonCalls.contains(token.text)) || member {
                    operations.insert(token.text)
                    weight += 1
                }
            }
        }
        let shape = statementIDs[normalized, default: statementIDs.count]
        statementIDs[normalized] = shape
        return Statement(shape: shape, tokenCount: normalized.count, weight: weight,
                         startsWithControl: Self.controlOperations.contains(firstToken), operations: operations.sorted(),
                         locals: names, startLine: tokens[range.lowerBound].line, endLine: tokens[range.upperBound - 1].endLine)
    }

    private mutating func id(for token: String) -> Int {
        if let id = tokenIDs[token] { return id }
        let id = tokenIDs.count
        tokenIDs[token] = id
        return id
    }

    private mutating func recordForwarders(_ parsed: AbstractionSource, file: File) {
        let declarations = Dictionary(grouping: parsed.functions, by: \.name)
        let relevantNames = Set(parsed.functions.filter(\.isPrivateHelper).map(\.name))
        guard !relevantNames.isEmpty else { return }
        var callSites: [String: [SourceLocation]] = [:]
        for (index, token) in parsed.tokens.dropLast().enumerated()
        where relevantNames.contains(token.text) && parsed.tokens[index + 1].text == "(" {
            if declarations[token.text, default: []].contains(where: { $0.line == token.line }) { continue }
            callSites[token.text, default: []].append(SourceLocation(path: file.path, line: token.line))
        }

        for function in parsed.functions where function.isPrivateHelper {
            guard let parameters = function.parameters, let call = parsed.singleCall(in: function.body),
                  call.name != function.name, parameters.map(\.name) == call.arguments.map(\.name),
                  declarations[function.name]?.count == 1,
                  let sites = callSites[function.name], !sites.isEmpty else { continue }
            let targets = declarations[call.name, default: []].filter {
                $0.owner == function.owner && $0.parameters?.count == parameters.count
            }
            guard targets.count == 1, let target = targets.first, let targetParameters = target.parameters,
                  target.isStatic == function.isStatic, target.resultAndEffects == function.resultAndEffects,
                  targetParameters.map(\.type) == parameters.map(\.type),
                  parsed.labelsMatch(call.arguments, parameters: targetParameters) else { continue }
            let name = [function.owner, function.name].compactMap { $0 }.joined(separator: ".")
            let targetName = [target.owner, target.name].compactMap { $0 }.joined(separator: ".")
            forwarders.append(Forwarder(location: SourceLocation(path: file.path, line: function.line),
                                        function: file.occurrence(start: function.line, end: function.endLine, symbol: name),
                                        target: file.occurrence(start: target.line, end: target.endLine, symbol: targetName),
                                        name: function.name, callee: call.name, callSites: Array(sites.prefix(12))))
        }
    }

    mutating func finishComparison(history: AbstractionHistory) throws {
        swiftDependencies = try SwiftDependencyGraph.analyze(swiftFiles)
        swiftFiles.removeAll()
        tokenIDs.removeAll()
        statementIDs.removeAll()
        var groups = compactTransitions
        compactTransitions.removeAll()
        for (seed, spans) in seeds where spans.count > 1 {
            try Task.checkCancellation()
            guard spans.count <= Self.maxSeedOccurrences else {
                omittedRepeatedSeeds += 1
                continue
            }
            for (index, span) in spans.enumerated().dropFirst() {
                for peer in spans[..<index] {
                    guard let (left, right) = align(peer, span) else { continue }
                    let key = group(for: left, in: seed.domain)
                    groups[key, default: []].formUnion([left, right])
                }
            }
        }
        seeds.removeAll()
        var candidates: [Ranked] = []
        for (group, spans) in groups where spans.count > 1 {
            try Task.checkCancellation()
            if let candidate = rank(group, spans: spans, history: history) { candidates.append(candidate) }
        }
        candidates.sort {
            if $0.rank != $1.rank { return $0.rank > $1.rank }
            if $0.report.matchingStatements != $1.report.matchingStatements {
                return $0.report.matchingStatements > $1.report.matchingStatements
            }
            let lhs = $0.report.occurrences
            let rhs = $1.report.occurrences
            if lhs.lexicographicallyPrecedes(rhs, by: Self.precedes) { return true }
            if rhs.lexicographicallyPrecedes(lhs, by: Self.precedes) { return false }
            if $0.group.shapes != $1.group.shapes {
                return $0.group.shapes.lexicographicallyPrecedes($1.group.shapes)
            }
            return $0.group.bindings.lexicographicallyPrecedes($1.group.bindings)
        }
        var covered: [String: [Footprint]] = [:]
        for candidate in candidates {
            let report = candidate.report
            var overlaps: [Int: Int] = [:]
            for occurrence in report.occurrences {
                var seen = Set<Int>()
                for span in covered[occurrence.path, default: []] {
                    let overlap = min(span.end, occurrence.endLine) - max(span.start, occurrence.startLine) + 1
                    if overlap * 4 >= (occurrence.endLine - occurrence.startLine + 1) * 3,
                       seen.insert(span.index).inserted {
                        overlaps[span.index, default: 0] += 1
                    }
                }
            }
            guard !overlaps.contains(where: { $0.value == report.occurrences.count }) else { continue }
            let index = repetitions.count
            repetitions.append(report)
            for occurrence in report.occurrences {
                covered[occurrence.path, default: []].append(Footprint(index: index, start: occurrence.startLine,
                                                                       end: occurrence.endLine))
            }
        }
        files.removeAll()
        blocks.removeAll()
    }

    private func align(_ a: Span, _ b: Span) -> (Span, Span)? {
        guard a.gap == nil || b.gap == nil else { return nil }
        let lhs = blocks[a.block].statements
        let rhs = blocks[b.block].statements
        var a = a
        var b = b
        while a.end - a.start + 1 < Self.maxAlignedStatements, a.start > 0, b.start > 0, lhs[a.start - 1].weight > 0,
              lhs[a.start - 1].shape == rhs[b.start - 1].shape,
              a.block != b.block || b.start - 1 > a.end {
            a = Span(block: a.block, start: a.start - 1, end: a.end, gap: a.gap)
            b = Span(block: b.block, start: b.start - 1, end: b.end, gap: b.gap)
        }
        while a.end - a.start + 1 < Self.maxAlignedStatements, a.end + 1 < lhs.count, b.end + 1 < rhs.count, lhs[a.end + 1].weight > 0,
              lhs[a.end + 1].shape == rhs[b.end + 1].shape,
              a.block != b.block || a.end + 1 < b.start {
            a = Span(block: a.block, start: a.start, end: a.end + 1, gap: a.gap)
            b = Span(block: b.block, start: b.start, end: b.end + 1, gap: b.gap)
        }
        if a.block == b.block && a.end >= b.start { return nil }
        if (a.gap != nil || b.gap != nil) && a.indices.count < 3 { return nil }
        guard consistentLocals(a, b) else { return nil }
        return (a, b)
    }

    private func consistentLocals(_ a: Span, _ b: Span) -> Bool {
        var forward: [String: String] = [:]
        var reverse: [String: String] = [:]
        for (left, right) in zip(a.indices, b.indices) {
            for (lhs, rhs) in zip(blocks[a.block].statements[left].locals, blocks[b.block].statements[right].locals) {
                if let mapped = forward.updateValue(rhs, forKey: lhs), mapped != rhs { return false }
                if let mapped = reverse.updateValue(lhs, forKey: rhs), mapped != lhs { return false }
            }
        }
        return true
    }

    private func group(for span: Span, in domain: Domain) -> Group {
        let statements = blocks[span.block].statements
        var ids: [String: Int] = [:]
        var shapes: [Int] = []
        var bindings: [Int] = []
        for index in span.indices {
            let statement = statements[index]
            shapes.append(statement.shape)
            for local in statement.locals {
                let id = ids[local, default: ids.count]
                ids[local] = id
                bindings.append(id)
            }
        }
        return Group(domain: domain, shapes: shapes, bindings: bindings)
    }

    private func rank(_ group: Group, spans: Set<Span>, history: AbstractionHistory) -> Ranked? {
        let ordered = spans.sorted {
            let lhs = blocks[$0.block]
            let rhs = blocks[$1.block]
            if lhs.file != rhs.file { return lhs.file < rhs.file }
            if lhs.statements[$0.start].startLine != rhs.statements[$1.start].startLine {
                return lhs.statements[$0.start].startLine < rhs.statements[$1.start].startLine
            }
            if ($0.gap == nil) != ($1.gap == nil) { return $0.gap == nil }
            if $0.block != $1.block { return $0.block < $1.block }
            if $0.end != $1.end { return $0.end < $1.end }
            return ($0.gap ?? -1) < ($1.gap ?? -1)
        }
        guard let reference = ordered.first(where: { $0.gap == nil }) else { return nil }
        let statements = blocks[reference.block].statements[reference.start...reference.end]
        let tokenCount = statements.reduce(0) { $0 + $1.tokenCount }
        let operations = Set(statements.flatMap(\.operations))
        let controls = operations.intersection(Self.controlOperations).count
        let minimumTwoStatementTokens = statements.contains(where: \.startsWithControl) ? 22 : 25
        guard statements.count >= 3 || tokenCount >= minimumTwoStatementTokens,
              operations.count >= 2 else { return nil }
        var occurrences: [Occurrence] = []
        var lastByFile: [Int: Occurrence] = [:]
        var sawGap = false
        var renamed = false
        for span in ordered {
            let block = blocks[span.block]
            let start = block.statements[span.start].startLine
            let end = block.statements[span.end].endLine
            if let last = lastByFile[block.file], last.endLine >= start { continue }
            let occurrence = files[block.file].occurrence(start: start, end: end, symbol: block.symbol,
                                                         extra: span.gap.map { block.statements[$0].startLine })
            occurrences.append(occurrence)
            lastByFile[block.file] = occurrence
            sawGap = sawGap || span.gap != nil
            renamed = renamed || zip(reference.indices, span.indices).contains {
                blocks[reference.block].statements[$0].locals != block.statements[$1].locals
            }
        }
        guard occurrences.count >= 2 else { return nil }
        let paths = Set(occurrences.map(\.path))
        let coChanges = paths.count > 1 ? history.coChanges(in: paths) : nil
        let strongestCoChange = history.strongestPair(in: paths)
        let components = Set(occurrences.map(\.component))
        let entryPoints = occurrences.count { occurrence in
            guard let name = occurrence.symbol?.split(separator: ".").last else { return false }
            return AbstractionSource.isLifecycleEntry(String(name))
        }
        let lifecycleOnly = entryPoints == occurrences.count
        let evidence = min(tokenCount, 100) / 4 + min(statements.count, 12) * 2 + controls * 4
            + min(occurrences.count - 2, 5) * 2 + (strongestCoChange.map { Int(($0.jaccard * 12).rounded()) } ?? 0)
            - (sawGap ? 5 : 0) - (components.count > 1 ? 5 : 0) - (lifecycleOnly ? 24 : 0)
        let isProduction = group.domain.kind == .production && group.domain.release == nil
        let priority: Repetition.Priority = isProduction && !lifecycleOnly && evidence >= 26 ? .high
            : (evidence >= 16 && group.domain.release == nil ? .medium : .low)
        let boost = isProduction ? 200 : (group.domain.kind == .test && group.domain.release == nil ? 100 : 0)
        return Ranked(rank: boost + evidence, group: group, report: Repetition(
            occurrences: occurrences, priority: priority, match: sawGap ? .oneExtraStatement : renamed ? .renamedLocals : .sameTokens,
            matchingStatements: statements.count, matchingTokens: tokenCount, sharedOperations: operations.sorted(),
            scope: group.domain.kind, release: group.domain.release, coChangingCommits: coChanges,
            strongestCoChange: strongestCoChange, frameworkEntryPoints: entryPoints))
    }

    private static func precedes(_ lhs: Occurrence, _ rhs: Occurrence) -> Bool {
        if lhs.path != rhs.path { return lhs.path < rhs.path }
        if lhs.startLine != rhs.startLine { return lhs.startLine < rhs.startLine }
        if lhs.endLine != rhs.endLine { return lhs.endLine < rhs.endLine }
        return (lhs.additionalStatementLine ?? 0) < (rhs.additionalStatementLine ?? 0)
    }
}
