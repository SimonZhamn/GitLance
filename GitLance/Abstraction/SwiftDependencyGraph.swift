import Foundation

nonisolated enum SwiftDependencyGraph {
    struct Source: Sendable {
        var declarations: Set<String> = []
        var imports: Set<String> = []
        var typeParameters: [[String]: Set<String>] = [:]
        var references: [Reference] = []
    }

    struct Reference: Sendable {
        let parts: [String]
        let owner: [String]
        let line: Int
    }

    struct File: Sendable {
        let path: String
        let module: Module
        let source: Source
    }

    struct Module: Hashable, Sendable {
        let root: String
        let name: String?

        init(path: String, component: String, packageRoots: Set<String>) {
            let parts = path.split(separator: "/")
            if let source = parts.dropLast(2).indices.last(where: {
                parts[$0] == "Sources" && packageRoots.contains(parts[..<$0].joined(separator: "/"))
            }) {
                root = parts[...(source + 1)].joined(separator: "/")
                name = String(parts[source + 1]).replacingOccurrences(of: "-", with: "_")
            } else {
                root = component
                name = nil
            }
        }
    }

    struct Dependency: Encodable, Sendable {
        let from: SourceLocation
        let to: String
        let type: String
    }

    struct Coupling: Encodable, Sendable {
        let path: String
        let incoming: Int
        let outgoing: Int
    }

    struct Report: Encodable, Sendable {
        let analyzedFiles: Int
        let resolvedReferences: Int
        let unresolvedReferences: Int
        let connectedFiles: Int
        let reachableFilePairs: Int?
        let propagationCost: Double?
        let connectedPropagationCost: Double?
        let crossModuleDependencies: Int
        let dependencies: [Dependency]
        let coupling: [Coupling]
        let cycles: [[String]]
    }

    private struct SymbolIndex {
        var declarations: [Module: [String: Set<Int>]] = [:]
        var typeParameters: [Module: [[String]: Set<String>]] = [:]
    }

    static func analyze(_ files: [File]) throws -> Report? {
        guard !files.isEmpty else { return nil }
        var symbols = SymbolIndex()
        var namedModules: [String: Set<Module>] = [:]
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            for name in file.source.declarations {
                symbols.declarations[file.module, default: [:]][name, default: []].insert(index)
            }
            for (owner, names) in file.source.typeParameters {
                symbols.typeParameters[file.module, default: [:]][owner, default: []].formUnion(names)
            }
            if let name = file.module.name { namedModules[name, default: []].insert(file.module) }
        }

        var edges = [[Int]](repeating: [], count: files.count)
        var reverse = edges
        var dependencies: [Dependency] = []
        var resolved = 0
        var unresolved = 0
        var crossModule = 0
        for (index, file) in files.enumerated() {
            try Task.checkCancellation()
            let imports = file.source.imports.compactMap { name -> Module? in
                guard let modules = namedModules[name], modules.count == 1 else { return nil }
                return modules.first
            }
            var targets: [Int: Reference] = [:]
            for reference in file.source.references {
                guard let target = resolve(reference, from: file, imports: imports, in: symbols) else {
                    unresolved += 1
                    continue
                }
                resolved += 1
                guard target != index, targets[target] == nil else { continue }
                targets[target] = reference
            }
            for target in targets.keys.sorted() {
                guard let reference = targets[target] else { continue }
                edges[index].append(target)
                reverse[target].append(index)
                if file.module != files[target].module { crossModule += 1 }
                dependencies.append(Dependency(from: .init(path: file.path, line: reference.line),
                                               to: files[target].path, type: reference.parts.joined(separator: ".")))
            }
        }

        let connected = edges.indices.filter { !edges[$0].isEmpty || !reverse[$0].isEmpty }
        let components = try stronglyConnectedComponents(of: edges, reverse: reverse, vertices: connected)
        let cycles = components.filter { $0.count > 1 }.map { $0.map { files[$0].path }.sorted() }
            .sorted { $0.lexicographicallyPrecedes($1) }
        let coupling = connected.map {
            Coupling(path: files[$0].path, incoming: reverse[$0].count, outgoing: edges[$0].count)
        }
        let reachableWithoutSelf = try reachablePairs(in: edges, components: components)
        let reachable = reachableWithoutSelf.map { $0 + files.count }
        return Report(analyzedFiles: files.count, resolvedReferences: resolved, unresolvedReferences: unresolved,
                      connectedFiles: connected.count, reachableFilePairs: reachable,
                      propagationCost: reachable.map { Double($0) / pow(Double(files.count), 2) },
                      connectedPropagationCost: connected.count > 1
                        ? reachableWithoutSelf.map { Double($0) / (Double(connected.count) * Double(connected.count - 1)) }
                        : nil,
                      crossModuleDependencies: crossModule, dependencies: dependencies, coupling: coupling, cycles: cycles)
    }

    private static func resolve(_ reference: Reference, from file: File, imports: [Module],
                                in symbols: SymbolIndex) -> Int? {
        let parts = reference.parts
        guard let root = parts.first else { return nil }
        let local = symbols.declarations[file.module, default: [:]]
        let suffix = parts.joined(separator: ".")

        for depth in (0...reference.owner.count).reversed() {
            let scope = Array(reference.owner.prefix(depth))
            if symbols.typeParameters[file.module]?[scope]?.contains(root) == true { return nil }
            let prefix = scope.isEmpty ? "" : scope.joined(separator: ".") + "."
            if let targets = local[prefix + suffix] { return targets.count == 1 ? targets.first : nil }
            if parts.count > 1, local[prefix + root] != nil { return nil }
        }

        let modules = imports + [file.module]
        if parts.count > 1, let module = modules.first(where: { $0.name == root }) {
            let targets = symbols.declarations[module]?[parts.dropFirst().joined(separator: ".")]
            return targets?.count == 1 ? targets?.first : nil
        }
        var targets: Set<Int> = []
        for module in imports {
            targets.formUnion(symbols.declarations[module]?[suffix] ?? [])
        }
        return targets.count == 1 ? targets.first : nil
    }

    private static func stronglyConnectedComponents(of edges: [[Int]], reverse: [[Int]],
                                                    vertices: [Int]) throws -> [[Int]] {
        var visited = [Bool](repeating: false, count: edges.count)
        var finish: [Int] = []
        for vertex in vertices where !visited[vertex] {
            try Task.checkCancellation()
            visited[vertex] = true
            var stack = [(vertex: vertex, next: 0)]
            while let step = stack.popLast() {
                if step.next == edges[step.vertex].count {
                    finish.append(step.vertex)
                } else {
                    stack.append((step.vertex, step.next + 1))
                    let target = edges[step.vertex][step.next]
                    if !visited[target] {
                        visited[target] = true
                        stack.append((target, 0))
                    }
                }
            }
        }

        var components: [[Int]] = []
        for vertex in finish.reversed() where visited[vertex] {
            try Task.checkCancellation()
            visited[vertex] = false
            var stack = [vertex]
            var members: [Int] = []
            while let member = stack.popLast() {
                members.append(member)
                for predecessor in reverse[member] where visited[predecessor] {
                    visited[predecessor] = false
                    stack.append(predecessor)
                }
            }
            components.append(members)
        }
        return components
    }

    static let maxReachabilityComponents = 8_192

    private static func reachablePairs(in edges: [[Int]], components: [[Int]]) throws -> Int? {
        guard components.count <= maxReachabilityComponents else { return nil }
        let sizes = components.map(\.count)
        var membership = [Int](repeating: -1, count: edges.count)
        for (component, members) in components.enumerated() {
            for member in members { membership[member] = component }
        }

        let wordCount = (components.count + UInt64.bitWidth - 1) / UInt64.bitWidth
        var reachable = [[UInt64]](repeating: [], count: components.count)
        var pairs = 0
        // Kosaraju’s second pass yields components in topological order.
        for component in components.indices.reversed() {
            try Task.checkCancellation()
            var words = [UInt64](repeating: 0, count: wordCount)
            words[component / UInt64.bitWidth] = 1 << (component % UInt64.bitWidth)
            let successors = Set(components[component].lazy.flatMap { edges[$0] }.map { membership[$0] })
            for target in successors where target != component {
                for index in words.indices { words[index] |= reachable[target][index] }
            }
            var reachableFiles = 0
            for (index, var bits) in words.enumerated() {
                while bits != 0 {
                    reachableFiles += sizes[index * UInt64.bitWidth + bits.trailingZeroBitCount]
                    bits &= bits - 1
                }
            }
            pairs += sizes[component] * (reachableFiles - 1)
            reachable[component] = words
        }
        return pairs
    }
}
