// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Whether the calculator's code could read what this app keeps in its Keychain: the AI key and the signing certificate.
/// iOS keeps it out when the two parts of the app were signed with separate profiles, and can't when they share one.
public enum IsolationOutcome: String, Codable, CaseIterable, Sendable {
    /// iOS keeps it out. Only this may offer web access and packages.
    case separate
    /// It could read them, so it isn't opened.
    case exposed
    /// The check couldn't tell: a locked device, a Keychain error, no answer in time, or a simulator. It opens, without web
    /// access and packages.
    case unknown
}

/// The status codes of one check, nil where the Keychain wasn't asked or didn't answer. Nothing else is ever kept of it.
public struct IsolationCodes: Equatable, Sendable {
    /// The app saving its marker, and reading it back.
    public var hostSave: Int32?, hostRead: Int32?
    /// The calculator's process saving an item of its own, and reading it back.
    public var guestSave: Int32?, guestRead: Int32?
    /// The calculator's process looking for the app's marker.
    public var marker: Int32?
    /// The app reading its marker once more, after that and before the calculator's code is loaded.
    public var hostReread: Int32?

    public init(hostSave: Int32? = nil, hostRead: Int32? = nil, guestSave: Int32? = nil, guestRead: Int32? = nil, marker: Int32? = nil,
                hostReread: Int32? = nil) {
        self.hostSave = hostSave; self.hostRead = hostRead
        self.guestSave = guestSave; self.guestRead = guestRead
        self.marker = marker
        self.hostReread = hostReread
    }

    /// Whether the calculator's process has said anything.
    public var isReported: Bool { guestSave != nil || guestRead != nil || marker != nil }

    /// With what the calculator's process reported.
    func adding(_ guest: IsolationCodes) -> IsolationCodes {
        var codes = self
        codes.guestSave = guest.guestSave; codes.guestRead = guest.guestRead; codes.marker = guest.marker
        return codes
    }
}

extension IsolationOutcome {
    private static let success: Int32 = 0             // errSecSuccess
    private static let itemNotFound: Int32 = -25300   // errSecItemNotFound
    private static let interactionNotAllowed: Int32 = -25308   // errSecInteractionNotAllowed: the device is locked

    /// The one place that says what the codes mean. `isProof` is false on a simulator, which doesn't keep apps apart the way
    /// a device does: whatever it answers, nothing is known.
    public init(_ codes: IsolationCodes, isProof: Bool) {
        let controls = [codes.hostSave, codes.hostRead, codes.guestSave, codes.guestRead, codes.hostReread]
        self = switch codes.marker {
        case _ where !isProof: .unknown
        // The marker's name is new for each launch, so finding it is enough.
        case Self.success: .exposed
        case Self.itemNotFound where controls.allSatisfy { $0 == Self.success }: .separate
        default: .unknown
        }
    }

    /// The marker's code that makes a check whose controls passed come out as this. For DEBUG runs that force an outcome.
    public var forcedMarker: Int32 {
        switch self {
        case .separate: Self.itemNotFound
        case .exposed: Self.success
        case .unknown: Self.interactionNotAllowed
        }
    }
}

/// One check and what came of it.
public struct IsolationCheck: Equatable, Sendable {
    /// Nothing has been checked since the app started.
    public static let notRun = IsolationCheck(codes: IsolationCodes(), isProof: false)
    /// What a launch that was refused records as its reason. `PlainReason` has the words for it.
    public static let refusal = "isolation: exposed"
    /// What a new version records when it was given up while it waited for Open, because the calculator turned out exposed.
    public static let givenUp = "isolation: exposed, given up before Open"

    public let codes: IsolationCodes
    public let outcome: IsolationOutcome

    public init(codes: IsolationCodes, isProof: Bool) {
        self.codes = codes
        outcome = IsolationOutcome(codes, isProof: isProof)
    }

    /// Whether it says something the last one written down didn't.
    public func isNews(after last: IsolationCheck?) -> Bool { self != last }
}
