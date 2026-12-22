// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

struct BuildFoldersTests {
    let temp: TempDirectory
    var root: URL { temp.url.appendingPathComponent("Build", isDirectory: true) }

    init() throws { temp = try TempDirectory() }

    @Test func aNewProcessFolderRemovesEveryEarlierProcessesFolder() throws {
        let earlier = try BuildFolders.makeProcessFolder(root: root, id: "earlier")
        try Data("lib".utf8).write(to: earlier.appendingPathComponent("Edit1.dylib"))
        try Data("stray".utf8).write(to: root.appendingPathComponent("stray.txt"))

        let mine = try BuildFolders.makeProcessFolder(root: root, id: "mine")

        let left = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(left == ["mine"])
        #expect(FileManager.default.fileExists(atPath: mine.path))
    }

    @Test func theProcessFolderStartsEmptyEvenIfItsNameWasUsedBefore() throws {
        let first = try BuildFolders.makeProcessFolder(root: root, id: "same")
        try Data("old".utf8).write(to: first.appendingPathComponent("Edit1.o"))

        let again = try BuildFolders.makeProcessFolder(root: root, id: "same")

        #expect(try FileManager.default.contentsOfDirectory(atPath: again.path).isEmpty)
    }
}
