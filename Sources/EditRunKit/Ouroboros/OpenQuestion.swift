// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The question before a version with other people's code, or with a first use of the internet, is opened: what the sheet says, in
/// order. "May use", because it is known only from names in the code (`NetworkHint`). Every name in it is an address, never something a package or a page says about itself.
public struct OpenQuestion: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case package, internet, appleServices, pages, downloads }

    public struct Row: Equatable, Sendable {
        public let kind: Kind
        public let title: String
        public let details: [String]

        /// All of it, for VoiceOver.
        public var spoken: String {
            switch kind {
            case .package: (["Package \(title)"] + details).joined(separator: ". ")
            case .internet, .appleServices, .pages, .downloads: ([title] + (details.isEmpty ? [] : [details.joined(separator: ", ")])).joined(separator: " ")
            }
        }
    }

    public static let title = "Open this version?"
    private static let toAnyone = "This code could send your tape, and anything you've allowed, such as contacts or location, somewhere."
    private static let toApple = "This code could send Apple what it looks up, such as a place or what you say."
    private static let limit = "The app can't see code that hides what it does."
    public static let open = "Open"
    public static let dontOpen = "Don't open"

    public let intro: String
    public let rows: [Row]
    public let warning: String

    /// `isRepaired`: the AI had to repair the change, and this is new since the person was last asked.
    public init(_ outside: OutsideContent, isRepaired: Bool) {
        intro = isRepaired ? "Your change needed a repair. This is new in it:" : "Your change is ready. This is new in it:"
        let isOnlyAboutApple = outside.startsUsingAppleServices && !outside.startsUsingWeb && outside.packages.isEmpty
        warning = "\(isOnlyAboutApple ? Self.toApple : Self.toAnyone) \(Self.limit)"
        let pages = Self.hosts(outside.pages.map(\.host)), downloads = Self.hosts(outside.downloads.map(\.host))
        rows = outside.packages.map(Self.row)
            + (outside.startsUsingWeb ? [Row(kind: .internet, title: "May use the internet for the first time", details: [])] : [])
            + (outside.startsUsingAppleServices ? [Row(kind: .appleServices, title: "May use Apple's online services, such as maps or speech", details: [])] : [])
            + (pages.isEmpty ? [] : [Row(kind: .pages, title: "The AI read pages on", details: pages)])
            + (downloads.isEmpty ? [] : [Row(kind: .downloads, title: "The AI downloaded files from", details: downloads)])
    }

    private static func row(_ package: OutsideContent.Package) -> Row {
        let site = package.host == "github.com" ? "GitHub" : package.host
        let needing = package.neededBy.map { "Needed by \(list($0.map(short)))" }
        return Row(kind: .package, title: "\(short(package.name)) \(package.version)",
                   details: ["\(site): \(package.name)", needing, package.replaces.map { "Replaces version \($0)" }].compactMap { $0 })
    }

    /// For the Log: what an edit brought in, or would have. Nil when nothing came from outside.
    public static func logLine(_ outside: OutsideContent?, wasKept: Bool) -> String? {
        guard let outside, !outside.isEmpty else { return nil }
        let packages = list(outside.packages.map { "\(short($0.name)) \($0.version)" })
        let network = list([outside.startsUsingWeb ? "the internet" : nil, outside.startsUsingAppleServices ? "Apple's online services" : nil].compactMap { $0 })
        let pages = list(hosts(outside.pages.map(\.host))), downloads = list(hosts(outside.downloads.map(\.host)))
        let read = list([pages.isEmpty ? nil : "read pages on \(pages)", downloads.isEmpty ? nil : "downloaded files from \(downloads)"].compactMap { $0 })
        return [packages.isEmpty ? nil : "\(wasKept ? "It added" : "It would have added") \(packages) from GitHub.",
                network.isEmpty ? nil : "Its code may use \(network) for the first time.",
                read.isEmpty ? nil : "The AI \(read)."].compactMap { $0 }.joined(separator: " ")
    }

    private static func hosts(_ all: [String]) -> [String] { all.reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    private static func short(_ name: String) -> String { name.split(separator: "/").last.map(String.init) ?? name }

    private static func list(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
    }
}
