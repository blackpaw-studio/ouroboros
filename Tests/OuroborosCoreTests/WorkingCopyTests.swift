// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation
import Testing
@testable import OuroborosCore

struct WorkingCopyTests {
    let temp: TempDirectory
    let copy: WorkingCopy
    let bundled = [SourceFile(name: "ContentView.swift", contents: "struct ContentView {}\n"),
                   SourceFile(name: "Theme.swift", contents: "enum Theme {}\n"),
                   SourceFile(name: "CounterCard.swift", contents: "struct CounterCard {}\n")]

    init() throws {
        temp = try TempDirectory()
        copy = WorkingCopy(root: temp.url)
    }

    @Test func seedingTwiceNeverOverwritesAnEditedFile() throws {
        let first = try copy.seed(from: bundled)
        try copy.store.write(file: "Theme.swift", contents: "enum Theme { static let red = 1 }\n", in: first.projectID)

        let second = try WorkingCopy(root: temp.url).seed(from: bundled)

        #expect(second.projectID == first.projectID)
        #expect(try copy.files().first { $0.name == "Theme.swift" }?.contents == "enum Theme { static let red = 1 }\n")
    }

    @Test func seedCopiesEveryBundledFileInOrder() throws {
        let seeded = try copy.seed(from: bundled)

        #expect(try copy.files() == bundled)
        #expect(seeded.seedDigest == SourceDigest.of(bundled))
    }

    @Test func aReservedNameCantBeWritten() throws {
        let seeded = try copy.seed(from: bundled)

        #expect(throws: ProjectStoreError.self) {
            _ = try copy.store.addFile(seeded.projectID, name: WorkingCopy.entryFileName, contents: "")
        }
        #expect(throws: ProjectStoreError.self) {
            try copy.store.write(file: "__ouroborosentry.swift", contents: "", in: seeded.projectID)
        }
    }

    @Test func aBundleWithTheReservedNameIsRefused() throws {
        #expect(throws: ProjectStoreError.self) {
            try copy.seed(from: bundled + [SourceFile(name: WorkingCopy.entryFileName, contents: "")])
        }
    }

    @Test func bundledSourcesAreReadSortedByName() throws {
        let folder = temp.url.appendingPathComponent("OuroborosSources")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in bundled { try Data(file.contents.utf8).write(to: folder.appendingPathComponent(file.name)) }
        try Data("notes".utf8).write(to: folder.appendingPathComponent("README.md"))

        #expect(try BundledSources.read(from: folder) == bundled.sorted { $0.name < $1.name })
    }
}
