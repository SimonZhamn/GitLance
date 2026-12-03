import Foundation
import Testing
@testable import GitLance

struct GitTreeEntryTests {
    @Test func preservesRawPathsAndDistinguishesRegularFilesFromSymlinks() throws {
        let path = Data([102, 9, 10, 255])
        let objectID = String(repeating: "a", count: 40)
        let regular = try #require(GitTreeEntry(Data("100755 blob \(objectID)\t".utf8) + path))
        let symlink = try #require(GitTreeEntry(Data("120000 blob \(objectID)\t".utf8) + path))

        #expect(regular.path == path)
        #expect(symlink.path == path)
        #expect(regular.isRegularFile)
        #expect(!symlink.isRegularFile)
        guard case .blob(let linkBlob) = symlink.file else {
            Issue.record("A symlink should preview its stored blob")
            return
        }
        #expect(linkBlob == objectID)
    }

    @Test func distinguishesDirectoriesFromSubmodules() throws {
        let objectID = String(repeating: "b", count: 64)
        let directory = try #require(GitTreeEntry(Data("040000 tree \(objectID)\tdirectory".utf8)))
        let submodule = try #require(GitTreeEntry(Data("160000 commit \(objectID)\tsubmodule".utf8)))

        #expect(directory.file == nil)
        #expect(!submodule.isRegularFile)
        guard case .submodule(let commitID) = submodule.file else {
            Issue.record("A submodule should reference its commit")
            return
        }
        #expect(commitID == objectID)
    }
}
