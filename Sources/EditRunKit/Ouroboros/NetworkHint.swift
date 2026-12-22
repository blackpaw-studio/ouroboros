// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What code may use the internet for. Apart, because they aren't the same thing to agree to: a map asks Apple, a request can send
/// anything anywhere.
public struct NetworkUse: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Anything that can reach a server, or another person, of the code's own choosing.
    public static let web = NetworkUse(rawValue: 1)
    /// The system's services that ask Apple's servers.
    public static let appleServices = NetworkUse(rawValue: 2)
}

/// A look through Swift source for what uses the internet. It reads text, not meaning. A web address in a comment counts, and code
/// that hides what it does, or is in a package, doesn't show. Where it can't tell, it says yes: one question too many is better
/// than one too few.
///
/// - Web: requests and sockets, web pages, pictures and films that can come from an address (`AsyncImage`, `AVPlayer`), map tiles from
///   a server of its own, what reaches other people (CloudKit, GameKit, devices nearby), and any web address.
/// - Apple's services: maps, place names, weather, speech, the music catalogue and the store.
/// - Neither: files on the phone, `AVAudioPlayer`, which plays only those, or a link to Settings, a phone number or a message.
public enum NetworkHint {
    private static let webTypes = [
        "URLSession", "URLRequest", "URLComponents", "NSURLConnection", "NWConnection", "NWListener", "NWBrowser", "NetworkConnection", "NetService",
        "WKWebView", "WebView", "WebPage", "SFSafariViewController", "AsyncImage",
        "AVPlayer", "AVQueuePlayer", "AVPlayerItem", "AVPlayerViewController", "AVURLAsset", "VideoPlayer", "MKTileOverlay",
        "getStreamsToHost", "getaddrinfo", "gethostbyname",
    ]
    /// The C interfaces, where the name goes on after this.
    private static let webPrefixes = ["CFSocket", "CFReadStream", "CFWriteStream", "CFStream", "CFHTTP", "CFHost", "nw_"]
    private static let webModules = ["Network", "WebKit", "CFNetwork", "SafariServices", "CloudKit", "LinkPresentation", "MultipeerConnectivity", "GameKit"]
    private static let web = [
        named(webTypes), #"\b(?:\#(webPrefixes.joined(separator: "|")))\w*"#, imported(webModules),
        #"\bsocket\s*\("#,
        #"\b(?:https?|wss?)://"#, #""(?:https?|wss?)""#,
        // An address made from text that isn't in sight.
        #"\bURL\s*\(\s*string\s*:(?!\s*(?:UIApplication\.open\w*SettingsURLString|"(?:tel|sms|mailto):))"#,
    ].joined(separator: "|")

    private static let appleServices = [
        named(["CLGeocoder", "MKMapView", "MKLocalSearch", "SFSpeechRecognizer"]),
        imported(["MapKit", "WeatherKit", "Speech", "MusicKit", "StoreKit"]),
    ].joined(separator: "|")

    private static func named(_ names: [String]) -> String { #"\b(?:\#(names.joined(separator: "|")))\b"# }

    private static func imported(_ modules: [String]) -> String {
        #"\bimport\s+(?:(?:struct|class|enum|protocol|func|typealias|let|var)\s+)?(?:\#(modules.joined(separator: "|")))\b"#
    }

    public static func uses(in source: String) -> NetworkUse {
        [(web, NetworkUse.web), (appleServices, .appleServices)].reduce(into: []) { found, kind in
            if source.range(of: kind.0, options: .regularExpression) != nil { found.insert(kind.1) }
        }
    }

    static func uses(in sources: some Sequence<String>) -> NetworkUse { sources.reduce(into: []) { $0.formUnion(uses(in: $1)) } }
}
