// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Plain words for why something didn't work, and what to do about it when there is something. The launcher, the signer,
/// the disk and the system write their reasons for a log ("preflight: certificateMissing"). The pill, the Log and the host
/// screen all show them through this, and the text as it was stays in the launch log and the system log.
public enum PlainReason {
    public static let unknown = "Something went wrong on this device. Try again."

    /// What a reason contains, and what is shown for it. The first that matches wins. What tells the person what to do needs a
    /// line here too, unless `isPlain` lets it pass: one with "A > B" in it doesn't.
    private static let known: [(signs: [String], words: String)] = [
        (["out of space", "enough space", "No space left"],
         "There isn't enough free space on this device. Free some up, then try again."),
        (["certificateMissing", "noCertificateFoundErr"],
         "There's no signing certificate on this device, so the calculator can't start. Import one in Settings."),
        // Before `refusal`, which it starts with.
        ([IsolationCheck.givenUp],
         IsolationCopy.givenUpDetail),
        ([IsolationCheck.refusal],
         IsolationCopy.isExposed),
        (["extensionMissing"],
         "This copy of the app is missing its runtime. Install it again with SideStore or AltStore."),
        (["latestCertificateInvalidErr", "checkCodeSignature"],
         "iOS didn't accept the signing certificate. It may have expired or been replaced. Import it again in Settings."),
        (["sign failed"],
         "The calculator couldn't be signed. Import your certificate again in Settings, then try again."),
        (["preflight:"],
         "The calculator couldn't start. Open Settings to check your signing setup."),
        (["install failed", "Can't open the installed app"],
         "The calculator couldn't be installed. Try again."),
        (["didn't show a scene"],
         "The calculator took too long to start."),
        (["did not exit"],
         "The calculator didn't close in time. Try again."),
        (["stopped before it started", "exited before it started"],
         "The calculator stopped before it had started."),
        (["Get the iOS SDK to build"],
         "The iOS SDK isn't on this device, and nothing can be built without it. Get it in Settings, under Signing & Runtime."),
        (["isn't downloaded on this device"],
         "A package couldn't be downloaded. Connect to the internet, then try again."),
        (["The compiler is busy"],
         "Something is still being built. Try again in a moment."),
    ]

    /// An error's own text, for a reason. A full disk is told from its code, since its text can be in any language and some
    /// errors only carry it inside another.
    public static func text(of error: any Error) -> String {
        isOutOfSpace(error) ? "No space left on device" : error.localizedDescription
    }

    private static func isOutOfSpace(_ error: any Error) -> Bool {
        let error = error as NSError
        let isFull = switch error.domain {
        case NSPOSIXErrorDomain: [ENOSPC, EDQUOT].contains(Int32(truncatingIfNeeded: error.code))
        case NSCocoaErrorDomain: error.code == CocoaError.fileWriteOutOfSpace.rawValue
        default: false
        }
        return isFull || error.underlyingErrors.contains(where: isOutOfSpace)
    }

    public static func words(for reason: String?) -> String? {
        guard let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return nil }
        // Written for the agent: "Ask the user to download it or switch the project's SDK in Build Settings."
        if let missing = reason.firstMatch(of: #/uses the iOS ([\d.]+) SDK, which isn't installed/#) {
            return "Your calculator is built with the iOS \(missing.1) SDK, which isn't on this device. Get it in Settings, under Signing & Runtime."
        }
        if let match = known.first(where: { $0.signs.contains { reason.contains($0) } }) { return match.words }
        if isPlain(reason) { return reason }
        // "The version couldn't be put back: <an error's own text>"
        let doing = reason.prefix { $0 != ":" } + "."
        return doing.count <= reason.count && isPlain(String(doing)) ? String(doing) : unknown
    }

    /// A whole sentence, with nothing in it that only a log needs: an error's type or code, a path, a value in brackets.
    private static func isPlain(_ text: String) -> Bool {
        guard let first = text.first, first.isUppercase || first.isNumber, let last = text.last, ".!?".contains(last) else { return false }
        return text.range(of: #"[_{}()<>\[\]/=:]|\w\.\w|Error\b|\berror -?\d|[Tt]he operation could"#, options: .regularExpression) == nil
    }
}
