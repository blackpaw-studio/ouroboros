// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What `version.json` holds. The number isn't in it: that is the entry's folder name, given when it is promoted.
public struct VersionRecord: Codable, Equatable, Sendable {
    public let prompt: String
    /// The agent's closing sentence.
    public let summary: String
    public let date: Date
    /// The version it was made from; nil for version 0.
    public let parent: Int?
    /// The app's `CFBundleVersion`, when it is an integer. It matches an installed app to its version.
    public let buildNumber: Int?
    /// SHA-256 of the app's executable, as built: unsigned and unpatched.
    public let executableHash: String
    /// It was there before the app kept versions, perhaps with changes in it. Nil in records from before this was noted.
    public let isAdopted: Bool?
    /// What its edit brought in from outside. Nil when it wasn't made by an edit, and in records from before this was kept.
    public let outside: OutsideContent?
    /// A reset built it from the files the app ships with. Nil for any other, and in records from before there were resets.
    public let isOriginal: Bool?

    public init(prompt: String, summary: String, date: Date, parent: Int?, buildNumber: Int?, executableHash: String, isAdopted: Bool? = nil,
                isOriginal: Bool? = nil, outside: OutsideContent? = nil) {
        self.outside = outside
        self.prompt = prompt; self.summary = summary; self.date = date
        self.parent = parent; self.buildNumber = buildNumber; self.executableHash = executableHash; self.isAdopted = isAdopted
        self.isOriginal = isOriginal
    }
}

/// A saved version of the calculator.
public struct Version: Equatable, Sendable, Identifiable {
    public let number: Int
    public let record: VersionRecord
    public var id: Int { number }

    public static let startedWith = "The calculator you started with"
    public static let original = "Original calculator"
    public static let beforeHistory = "Your calculator before History"
    /// What was asked for, or what it is when nothing was.
    public var request: String {
        if !record.prompt.isEmpty { return record.prompt }
        if record.isOriginal == true { return Self.original }
        guard number == 0 else { return "Kept as it was installed" }
        return record.isAdopted == true ? Self.beforeHistory : Self.startedWith
    }

    public init(number: Int, record: VersionRecord) { self.number = number; self.record = record }
}

/// What a new version is saved from. The source is taken from the project as it is at that moment.
public struct VersionDraft: Sendable {
    public let prompt: String
    public let summary: String
    public let date: Date
    public let parent: Int?
    /// The untouched, unsigned build, never the installed copy, which signing has changed.
    public let app: URL
    public let isAdopted: Bool
    public let outside: OutsideContent?
    public let isOriginal: Bool

    public init(prompt: String, summary: String, date: Date, parent: Int?, app: URL, isAdopted: Bool = false, isOriginal: Bool = false,
                outside: OutsideContent? = nil) {
        self.outside = outside
        self.prompt = prompt; self.summary = summary; self.date = date; self.parent = parent; self.app = app
        self.isAdopted = isAdopted; self.isOriginal = isOriginal
    }

    func record(of app: (executableHash: String, buildNumber: Int?)) -> VersionRecord {
        VersionRecord(prompt: prompt, summary: summary, date: date, parent: parent, buildNumber: app.buildNumber,
                      executableHash: app.executableHash, isAdopted: isAdopted ? true : nil, isOriginal: isOriginal ? true : nil,
                      outside: outside)
    }
}

/// Where an entry is: the new version that hasn't proved itself yet, or a numbered one.
public enum VersionPlace: Equatable, Sendable {
    case candidate
    case version(Int)
}

/// Where a version is on its way into the history.
public enum VersionLocation: Equatable, Sendable {
    /// Part of the history: its promote finished.
    case saved
    /// Not part of it. An interrupted promote can leave it at `.version(n)` instead of `.candidate`.
    case unfinished(VersionPlace)
}

public enum VersionPicture: Sendable {
    case full, thumbnail

    var fileName: String {
        switch self {
        case .full: "shot.heic"
        case .thumbnail: "thumb.jpg"
        }
    }
}

public enum VersionStoreError: Error, Equatable, Sendable {
    case notFound(VersionPlace)
    /// The entry is there but its record, app or source can't be trusted, so it is never launched.
    case damaged(VersionPlace)
    /// That number is or was another version's. Nothing is ever overwritten.
    case numberTaken(Int)
    /// The build to save isn't a real app folder with a plain executable.
    case unusableApp
    /// The app offered to `repair` isn't the one that version was built as.
    case wrongBuild(Int)
}
