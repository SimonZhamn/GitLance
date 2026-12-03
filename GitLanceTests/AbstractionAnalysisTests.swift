import Foundation
import Testing
@testable import GitLance

struct AbstractionAnalysisTests {
    @Test func groupsLocalRenamesAndAnInsertedStatement() throws {
        let source = """
        struct Editor {
            func apply(_ value: Int) -> Int {
                let result = calculate(value * 2)
                let selected = clamp(result, minimum: 3)
                return update(selected, retry: true)
            }
            func applyGroup(_ input: Int) -> Int {
                let output = calculate(input * 2)
                trace(output)
                let next = clamp(output, minimum: 3)
                return update(next, retry: true)
            }
            func applySelection(_ amount: Int) -> Int {
                let computed = calculate(amount * 2)
                let bounded = clamp(computed, minimum: 3)
                return update(bounded, retry: true)
            }
            func differentPolicy(_ value: Int) -> Int {
                let result = calculate(value * 2)
                let selected = clamp(result, minimum: 4)
                return update(selected, retry: false)
            }
        }
        """
        var structure = SourceStructure()
        let path = "Sources/Editor.swift"
        try structure.measure(source, path: path, scope: AbstractionScope(path: path, packageRoots: []), syntax: .swift)
        try structure.finishComparison(history: AbstractionHistory())
        let match = try #require(structure.repetitions.first)
        #expect(structure.repetitions.count == 1)
        #expect(match.match == .oneExtraStatement)
        #expect(match.matchingStatements == 3)
        #expect(match.occurrences.map(\.symbol) == ["Editor.apply", "Editor.applyGroup", "Editor.applySelection"])
        #expect(match.occurrences[1].additionalStatementLine == 9)
    }

    @Test func scopesReleaseAndTestMatchesAndKeepsOnlyTransparentForwarders() throws {
        let source = """
        class Editor : IDisposable
        {
            private int Normalize(int value)
            {
                var clean = Calculate(value * 2);
                var clamped = Clamp(clean, 3);
                return Update(clamped, true);
            }

            private int Forward(int value) => Normalize(value);
            private int Tint(int value) => Normalize(3);
            public int Run(int value)
            {
                return Forward(value);
            }
            public void Dispose() => resources.Dispose();
        }
        """
        let paths = ["BotV1/Editor.cs", "BotV2/Editor.cs", "BotV2/Other.cs",
                     "Tests/Editor.cs", "Tests/Other.cs", "Sources/Editor.cs", "Benchmarks/Editor.cs"]
        var structure = SourceStructure()
        for path in paths {
            try structure.measure(source, path: path, scope: AbstractionScope(path: path, packageRoots: []), syntax: .cSharp)
        }
        try structure.finishComparison(history: AbstractionHistory())
        #expect(structure.repetitions.count == 2)
        #expect(structure.repetitions[0].occurrences.map(\.path) == ["Tests/Editor.cs", "Tests/Other.cs"])
        #expect(structure.repetitions[1].release == "BotV2")
        #expect(structure.repetitions[1].occurrences.map(\.path) == ["BotV2/Editor.cs", "BotV2/Other.cs"])
        #expect(structure.forwarders.count == 1)
        let forwarder = try #require(structure.forwarders.first)
        #expect(forwarder.location.path == "Sources/Editor.cs")
        #expect(forwarder.name == "Forward")
        #expect(forwarder.callee == "Normalize")
    }

    @Test func keepsCloneGroupsWithDifferentCrossStatementBindings() throws {
        let source = """
        func first(_ a: Int, _ b: Int) -> Int {
            let result = build(a * 2, 3)
            mark(result, a)
            return save(result, b)
        }
        func second(_ x: Int, _ y: Int) -> Int {
            let result = build(x * 2, 3)
            mark(result, x)
            return save(result, y)
        }
        func third(_ a: Int, _ b: Int) -> Int {
            let result = build(a * 2, 3)
            mark(result, b)
            return save(result, a)
        }
        func fourth(_ x: Int, _ y: Int) -> Int {
            let result = build(x * 2, 3)
            mark(result, y)
            return save(result, x)
        }
        """
        let path = "Logic.swift"
        var structure = SourceStructure()
        try structure.measure(source, path: path, scope: AbstractionScope(path: path, packageRoots: []), syntax: .swift)
        try structure.finishComparison(history: AbstractionHistory())
        #expect(structure.repetitions.map { $0.occurrences.compactMap(\.symbol) } == [
            ["first", "second"], ["third", "fourth"]
        ])
    }

    @Test func groupsCompactStateTransitionsAndClearsTheCandidateAfterExtraction() throws {
        let path = "ColorFields.swift"
        let scope = AbstractionScope(path: path, packageRoots: [])
        let fields = ["SaturationBrightnessField", "HueField", "AlphaField"]
        let separate = fields.enumerated().map { index, field in
            """
            struct \(field) {
                private func setEditing(_ active: Bool) {
                    guard isEditing != active else { return }
                    isEditing = active
                    onEditingChanged(active)
                }

                var body: some View {
                    control.gesture(
                        DragGesture().onChanged { value in
                            setEditing(true)
                            updateComponent(\(index), value.location)
                        }.onEnded { _ in setEditing(false) }
                    )
                    .onDisappear { setEditing(false) }
                }
            }
            """
        }.joined(separator: "\n")
        let unrelated = """
        struct ObserverA {
            func update(_ active: Bool) {
                guard isEnabled else { return }
                isEditing = active
                onEditingChanged(active)
            }
        }
        struct ObserverB {
            func update(_ active: Bool) {
                guard isEnabled else { return }
                isEditing = active
                onEditingChanged(active)
            }
        }
        """

        var before = SourceStructure()
        try before.measure(separate + "\n" + unrelated, path: path, scope: scope, syntax: .swift)
        try before.finishComparison(history: AbstractionHistory())
        let candidate = try #require(before.repetitions.first)
        #expect(before.repetitions.count == 1)
        #expect(candidate.matchingStatements == 3)
        #expect(candidate.matchingTokens == 15)
        #expect(candidate.occurrences.compactMap(\.symbol) == fields.map { "\($0).setEditing" })

        let extracted = """
        struct ColorFieldDrag {
            private func setEditing(_ active: Bool) {
                guard isEditing != active else { return }
                isEditing = active
                onEditingChanged(active)
            }
        }
        """
        var after = SourceStructure()
        try after.measure(extracted + "\n" + unrelated, path: path, scope: scope, syntax: .swift)
        try after.finishComparison(history: AbstractionHistory())
        #expect(after.repetitions.isEmpty)
    }

    @Test func admitsShorterSharedLogicWithSpecificEvidence() throws {
        let source = ["first", "second"].map { name in
            """
            struct \(name) {
                func queue(_ id: Int) -> Int {
                    let key = keyFor(id + 1)
                    seal(key, id)
                    return send(key)
                }

                func updateIfReady(_ input: Int) {
                    guard isReady && canUpdate else { return }
                    update(input + offset, retries: 2, force: true)
                }

                func restore(_ value: Int) -> Int {
                    let cached = store.snapshot(for: value, mode: 0)
                    return store.restore(cached)
                }
            }
            """
        }.joined(separator: "\n")
        let path = "SharedLogic.swift"
        var structure = SourceStructure()
        try structure.measure(source, path: path, scope: AbstractionScope(path: path, packageRoots: []), syntax: .swift)
        try structure.finishComparison(history: AbstractionHistory())

        #expect(structure.repetitions.count == 2)
        let queue = try #require(structure.repetitions.first { $0.occurrences.first?.symbol == "first.queue" })
        #expect(queue.matchingStatements == 3)
        #expect(queue.occurrences.count == 2)
        let conditional = try #require(structure.repetitions.first { $0.occurrences.first?.symbol == "first.updateIfReady" })
        #expect(conditional.matchingStatements == 2)
        #expect((22..<25).contains(conditional.matchingTokens))
        #expect(conditional.occurrences.count == 2)
        #expect(conditional.priority == .low)
    }

    @Test func calculatesSwiftPropagationAndDistinguishesCycleMembers() throws {
        let files = [
            ("A.swift", "struct A { let next: B }"),
            ("B.swift", "struct B { let next: C }"),
            ("C.swift", "indirect enum C { case wrapped(B) }"),
            ("D.swift", "struct D {}"),
            ("Tests/TestLink.swift", "struct TestLink { let next: A }")
        ]
        var structure = SourceStructure()
        for (path, source) in files {
            try structure.measure(source, path: path, scope: AbstractionScope(path: path, packageRoots: []), syntax: .swift)
        }
        try structure.finishComparison(history: AbstractionHistory())
        let report = try #require(structure.swiftDependencies)
        #expect(report.analyzedFiles == 4)
        #expect(report.dependencies.map(\.to) == ["B.swift", "C.swift", "B.swift"])
        #expect(report.cycles == [["B.swift", "C.swift"]])
        #expect(report.reachableFilePairs == 8)
        #expect(report.propagationCost == 0.5)
        #expect(report.connectedPropagationCost == 4.0 / 6)
    }

    @Test func resolvesExplicitSwiftPMImportsAndRejectsShadowedAndAmbiguousTypes() throws {
        let files = [
            ("Sources/Models/Model.swift", "public struct Model {}"),
            ("Sources/Models/Other.swift", "public struct Duplicate {}"),
            ("Sources/Models/Conditional.swift", "public struct Duplicate {}"),
            ("Sources/Client/Client.swift", """
             import Models
             struct Client<Model> {
                 let generic: Model
                 let model: Models.Model
                 func use(_ item: Duplicate) {}
             }
             """),
            ("Sources/Other/Other.swift", "struct Other { let model: Model }")
        ]
        var structure = SourceStructure()
        for (path, source) in files {
            try structure.measure(source, path: path, scope: AbstractionScope(path: path, packageRoots: [""]),
                                  syntax: .swift, swiftPackageRoots: [""])
        }
        try structure.finishComparison(history: AbstractionHistory())
        let report = try #require(structure.swiftDependencies)
        let edge = try #require(report.dependencies.first)
        #expect(report.dependencies.count == 1)
        #expect(edge.type == "Models.Model")
        #expect(edge.from.line == 4)
        #expect(report.crossModuleDependencies == 1)
    }

    @Test func coChangeUsesSoloCommitsAndSkipsBulkCommits() throws {
        let overlap = ["A.swift", "B.swift"]
        let bulk = overlap + (0..<39).map { "bulk/\($0)" }
        let paths = [overlap, overlap, overlap, ["A.swift"], ["A.swift"], ["B.swift"], bulk, [], ["\nC.swift"]]
        let log = paths.enumerated().map { index, paths in
            "\0commit\(index)\0" + (paths.isEmpty ? "" : "\n" + paths.joined(separator: "\0") + "\0")
        }.joined()
        let history = AbstractionHistory(log: Data(log.utf8))
        let hotspots = try #require(history.hotspots(in: Set(overlap)))
        let pair = try #require(hotspots.first)
        #expect(history.sampledCommits == 9)
        #expect(history.commits?.count == 7)
        #expect(history.commits?.last == ["\nC.swift"])
        #expect(pair.jointCommits == 3)
        #expect(pair.firstFileCommits == 5)
        #expect(pair.secondFileCommits == 4)
        #expect(pair.unionCommits == 6)
        #expect(pair.jaccard == 0.5)

        let weak = AbstractionHistory(commits: [Set(overlap), Set(overlap), Set(overlap)] + Array(repeating: ["A.swift"], count: 4))
        #expect(weak.strongestPair(in: Set(overlap)) == nil)
    }
}
