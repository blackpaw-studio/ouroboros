// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// What one edit brought in that other people wrote, and what the calculator's code may use the internet for from then on.
/// Kept in the version's record and in the Log entry, for the app to tell the person about it or to ask them first.
///
/// Records from before this was kept have none, and older builds skip it. Reading one never fails: a version must not become
/// unusable because of what is said about it.
public struct OutsideContent: Codable, Equatable, Sendable {
    /// A package that the version this one was made from didn't have, or had in another version.
    public struct Package: Codable, Equatable, Sendable {
        /// `owner/repository`, from the address it was pinned at. Never a name the package gives itself.
        public let name: String
        public let version: String
        public let host: String
        /// Another package needs it; nobody asked for it by name.
        public let isDependency: Bool
        /// The packages that need it, by the same kind of name. Nil when there are none, and in older records.
        public let neededBy: [String]?
        /// The version it takes the place of. Nil for a package that wasn't there, and in older records.
        public let replaces: String?

        public init(name: String, version: String, host: String, isDependency: Bool, neededBy: [String]? = nil, replaces: String? = nil) {
            self.name = name; self.version = version; self.host = host; self.isDependency = isDependency
            self.neededBy = neededBy; self.replaces = replaces
        }
    }

    /// A page the AI read. What it said isn't kept.
    public struct Page: Codable, Equatable, Sendable {
        public let url: String
        public let host: String
        public init(url: String, host: String) { self.url = url; self.host = host }
    }

    /// A file the AI downloaded, and the server that sent it. It may have been deleted again since.
    public struct Download: Codable, Equatable, Sendable {
        public let name: String
        public let host: String
        public init(name: String, host: String) { self.name = name; self.host = host }
    }

    public let packages: [Package]
    public let pages: [Page]
    public let downloads: [Download]
    /// Hints from `NetworkHint`, one for each kind of use: the calculator's Swift names something of that kind, and the version it was
    /// made from didn't. It doesn't look inside packages, and it can be wrong both ways.
    public let startsUsingWeb: Bool
    public let startsUsingAppleServices: Bool

    public init(packages: [Package] = [], pages: [Page] = [], downloads: [Download] = [], startsUsingWeb: Bool = false,
                startsUsingAppleServices: Bool = false) {
        self.packages = packages; self.pages = pages; self.downloads = downloads
        self.startsUsingWeb = startsUsingWeb; self.startsUsingAppleServices = startsUsingAppleServices
    }

    /// Whatever is missing or can't be read counts as nothing.
    public init(from decoder: any Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys) -> T? { c.flatMap { try? $0.decodeIfPresent(T.self, forKey: key) } }
        self.init(packages: read(.packages) ?? [], pages: read(.pages) ?? [], downloads: read(.downloads) ?? [],
                  startsUsingWeb: read(.startsUsingWeb) ?? false, startsUsingAppleServices: read(.startsUsingAppleServices) ?? false)
    }

    public var isEmpty: Bool { packages.isEmpty && pages.isEmpty && downloads.isEmpty && !startsUsingWeb && !startsUsingAppleServices }
    /// Other people's code, or the internet, is in the calculator for the first time. This is what the app may ask about.
    public var changesWhatRuns: Bool { !packages.isEmpty || startsUsingWeb || startsUsingAppleServices }
}

extension OutsideContent {
    /// What a run's log shows: pages and downloads, each once.
    public init(log: [AgentLogEntry], packages: [Package] = [], startsUsing new: NetworkUse = []) {
        let pages = log.compactMap { entry -> Page? in
            if case .readPage(let url, _, let host, _, _) = entry.kind { Page(url: url, host: host) } else { nil }
        }
        let downloads = log.compactMap { entry -> Download? in
            if case .assetDownloaded(let name, _, let host) = entry.kind { Download(name: name, host: host) } else { nil }
        }
        self.init(packages: packages, pages: Self.once(pages), downloads: Self.once(downloads),
                  startsUsingWeb: new.contains(.web), startsUsingAppleServices: new.contains(.appleServices))
    }

    private static func once<T: Equatable>(_ all: [T]) -> [T] { all.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    /// With the pages and downloads of an earlier run of the same edit. What the project holds is known without it.
    func adding(_ earlier: OutsideContent) -> OutsideContent {
        OutsideContent(packages: packages, pages: Self.once(earlier.pages + pages), downloads: Self.once(earlier.downloads + downloads),
                       startsUsingWeb: startsUsingWeb, startsUsingAppleServices: startsUsingAppleServices)
    }

    /// Without what the person has already agreed to.
    func without(_ agreed: OutsideContent?) -> OutsideContent {
        guard let agreed else { return self }
        return OutsideContent(packages: packages.filter { !agreed.packages.contains($0) }, pages: pages.filter { !agreed.pages.contains($0) },
                              downloads: downloads.filter { !agreed.downloads.contains($0) }, startsUsingWeb: startsUsingWeb && !agreed.startsUsingWeb,
                              startsUsingAppleServices: startsUsingAppleServices && !agreed.startsUsingAppleServices)
    }

    /// Both together.
    func adding(all other: OutsideContent?) -> OutsideContent {
        guard let other else { return self }
        return OutsideContent(packages: Self.once(other.packages + packages), pages: Self.once(other.pages + pages),
                              downloads: Self.once(other.downloads + downloads), startsUsingWeb: startsUsingWeb || other.startsUsingWeb,
                              startsUsingAppleServices: startsUsingAppleServices || other.startsUsingAppleServices)
    }

    /// The pins of `new` that `old` doesn't have as they are.
    static func packages(in new: PackagesResolved, since old: PackagesResolved) -> [Package] {
        new.pins.filter { pin in
            guard let before = old.pin(for: pin.url) else { return true }
            return before.tag != pin.tag || before.commit != pin.commit
        }.map { pin in
            let needing = new.pins.filter { $0.dependencies.contains(pin.url) }.map { name(of: $0.url) }
            let before = old.pin(for: pin.url)?.tag
            return Package(name: name(of: pin.url), version: pin.tag, host: URL(string: pin.url)?.host ?? "",
                           isDependency: new.requirement(for: pin.url) == nil, neededBy: needing.isEmpty ? nil : needing,
                           replaces: before == pin.tag ? nil : before)
        }
    }

    private static func name(of url: String) -> String { (try? PackageURL.normalize(url))?.id ?? url }
}
