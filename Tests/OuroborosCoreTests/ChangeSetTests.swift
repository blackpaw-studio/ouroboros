// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

struct ChangeSetTests {
    let manifest = OuroborosManifest(repo: "o/r", baseBranch: "develop", baseCommit: String(repeating: "0", count: 40),
                                     sourcesRoot: "App",
                                     paths: ["Item.swift": "App/List/Item.swift", "Root.swift": "App/Root.swift",
                                             "Old.swift": "App/Old.swift"])
    let bundled = [SourceFile(name: "Item.swift", contents: "struct Item {}\n"),
                   SourceFile(name: "Old.swift", contents: "struct Old {}\n"),
                   SourceFile(name: "Root.swift", contents: "struct Root {}\n")]

    @Test func modifiedAddedAndDeletedFilesBecomeChangesInPathOrder() throws {
        let edited = [SourceFile(name: "Item.swift", contents: "struct Item { let x = 1 }\n"),
                      SourceFile(name: "Root.swift", contents: "struct Root {}\n"),
                      SourceFile(name: "Badge.swift", contents: "struct Badge {}\n")]

        let changes = try ChangeSet.make(bundled: bundled, edited: edited, manifest: manifest)

        #expect(changes == [
            .added(path: "App/Badge.swift", contents: "struct Badge {}\n"),
            .modified(path: "App/List/Item.swift", bundled: "struct Item {}\n", edited: "struct Item { let x = 1 }\n"),
            .deleted(path: "App/Old.swift", bundled: "struct Old {}\n"),
        ])
    }

    @Test func noEditsGiveNoChanges() throws {
        #expect(try ChangeSet.make(bundled: bundled, edited: bundled, manifest: manifest).isEmpty)
    }

    // A combining mark after `/`, `\` or NUL makes one Character equal to none of them; the scalar is still there.
    @Test(arguments: ["Sub/X.swift", "notes.txt", ".Hidden.swift", "", "X.swift/", "a/\u{0301}b.swift",
                      "a\\\u{0301}b.swift", "a\u{0}\u{0301}b.swift", "Café.swift", "Tab\tX.swift"])
    func anUnsafeNameIsRejected(_ name: String) {
        let edited = bundled + [SourceFile(name: name, contents: "x\n")]

        #expect(throws: ChangeSet.Rejection.invalidName(name)) {
            try ChangeSet.make(bundled: bundled, edited: edited, manifest: manifest)
        }
    }

    @Test func theReservedEntryFileIsRejected() {
        let edited = bundled + [SourceFile(name: WorkingCopy.entryFileName, contents: "x\n")]

        #expect(throws: ChangeSet.Rejection.reservedName(WorkingCopy.entryFileName)) {
            try ChangeSet.make(bundled: bundled, edited: edited, manifest: manifest)
        }
    }

    @Test func aBundledFileTheManifestDoesntNameIsOutsideTheEditableSet() {
        let stray = SourceFile(name: "Stray.swift", contents: "a\n")
        let edited = bundled + [SourceFile(name: "Stray.swift", contents: "b\n")]

        #expect(throws: ChangeSet.Rejection.outsideEditableSet("Stray.swift")) {
            try ChangeSet.make(bundled: bundled + [stray], edited: edited, manifest: manifest)
        }
    }

    @Test func aFileOverTheSizeLimitIsRejected() {
        let big = String(repeating: "a", count: ChangeSet.maxFileBytes + 1)
        let edited = [SourceFile(name: "Item.swift", contents: big)] + bundled.dropFirst()

        #expect(throws: ChangeSet.Rejection.tooLarge("App/List/Item.swift")) {
            try ChangeSet.make(bundled: bundled, edited: edited, manifest: manifest)
        }
    }
}
