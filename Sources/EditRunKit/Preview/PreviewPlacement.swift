// SPDX-License-Identifier: Apache-2.0
import Observation

/// Where the preview pane goes, while iOS still has something else on screen: it drops a sheet that starts before another
/// has gone. Both waits read the state as it is when they end, and a newer change ends the wait before it.
@MainActor @Observable
public final class PreviewPlacement {
    public enum Place: Equatable, Sendable { case column, sheet }

    /// Nil while the pane waits to be shown in its new place.
    public private(set) var place: Place?
    /// Another sheet is up or still going down.
    public private(set) var isBehindOther = false

    @ObservationIgnored private var isOtherShown = false
    @ObservationIgnored private var isCompact = false
    @ObservationIgnored private var placing: Task<Void, Never>?
    @ObservationIgnored private var returning: Task<Void, Never>?
    @ObservationIgnored private let isPresentingAnything: @MainActor () -> Bool
    @ObservationIgnored private let pause: @MainActor () async -> Void

    /// With `pauseLength`, about five seconds. The limit only covers something else staying up.
    private static let maxPauses = 170
    public static let pauseLength = Duration.milliseconds(30)

    /// - Parameters:
    ///   - isPresentingAnything: UIKit has a presentation up, or on its way down.
    ///   - pause: Waits `pauseLength`.
    public init(isPresentingAnything: @escaping @MainActor () -> Bool,
                pause: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: PreviewPlacement.pauseLength) }) {
        self.isPresentingAnything = isPresentingAnything
        self.pause = pause
    }

    public func appeared(isCompact: Bool) {
        self.isCompact = isCompact
        place = isCompact ? .sheet : .column
    }

    /// The window's width class changed (rotation, Split View).
    public func widthChanged(isCompact: Bool) {
        self.isCompact = isCompact
        placing?.cancel()
        place = nil
        placing = Task {
            // Behind another sheet it isn't presented anyway, and `returning` waits for that one.
            await waitForPresentations { self.isCompact && !isOtherShown }
            if !Task.isCancelled { place = self.isCompact ? .sheet : .column }
        }
    }

    /// Another sheet or alert of the screen came up, or began to go down.
    public func otherChanged(isShown: Bool) {
        isOtherShown = isShown
        returning?.cancel()
        if isShown { isBehindOther = true; return }
        returning = Task {
            await waitForPresentations { isCompact }
            if !Task.isCancelled { isBehindOther = false }
        }
    }

    private func waitForPresentations(while isNeeded: () -> Bool) async {
        for _ in 0..<Self.maxPauses {
            guard !Task.isCancelled, isNeeded(), isPresentingAnything() else { return }
            await pause()
        }
    }

    /// For tests: both waits are over.
    func settled() async {
        await placing?.value
        await returning?.value
    }
}
