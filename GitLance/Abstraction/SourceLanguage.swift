import Foundation

nonisolated enum SourceLanguage: String, CaseIterable, Encodable, Sendable {
    case swift, rust, go, python, ruby, shell, javascript, cSharp, cFamily, kotlin, lua

    init?(path: String) {
        switch (path as NSString).pathExtension.lowercased() {
        case "swift": self = .swift
        case "rs": self = .rust
        case "go": self = .go
        case "py", "pyw": self = .python
        case "rb": self = .ruby
        case "sh", "bash", "zsh": self = .shell
        case "js", "jsx", "mjs", "cjs", "ts", "tsx", "mts", "cts": self = .javascript
        case "cs": self = .cSharp
        case "java", "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "m", "mm", "metal",
             "hlsl", "glsl", "frag", "vert", "pde", "dart": self = .cFamily
        case "kt", "kts": self = .kotlin
        case "lua": self = .lua
        default: return nil
        }
    }

    var usesIndentation: Bool { self == .python }
    var script: Bool { [.ruby, .shell, .lua, .javascript].contains(self) }
    var infersBraceMethods: Bool { [.cSharp, .cFamily, .javascript, .go].contains(self) }
}
