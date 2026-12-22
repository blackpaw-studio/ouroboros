// SPDX-License-Identifier: Apache-2.0
/// Whether the preview pane is presented. On an iPhone the pane is a sheet, and iOS shows one sheet at a time: it makes way
/// for any other sheet and comes back once that one has gone. A value with no side effects: each change returns a new one.
public struct PreviewPanePresentation: Equatable, Sendable {
    /// The toolbar's toggle: the user has the preview open, on screen or waiting behind another sheet.
    public private(set) var isWanted = false
    private var isSheet = false
    private var isOtherShown = false

    public init() {}

    public var isPresented: Bool { isWanted && !isHeldBack }
    /// Wanted, but out of the way of another sheet.
    public var isHidden: Bool { isWanted && isHeldBack }
    private var isHeldBack: Bool { isSheet && isOtherShown }

    public func wanting(_ isWanted: Bool) -> Self { with { $0.isWanted = isWanted } }
    public func hosted(inSheet isSheet: Bool) -> Self { with { $0.isSheet = isSheet } }
    public func besideOther(_ isShown: Bool) -> Self { with { $0.isOtherShown = isShown } }

    /// The pane was taken down by a swipe, or by the system to make way for another sheet. Only the swipe closes it.
    public func dismissed() -> Self { isHidden ? self : wanting(false) }

    /// The toolbar's toggle was tapped. Over the agent's sheet it still can be, with the pane wanted or not: what the tap
    /// asks for is to see the preview, so that sheet makes way this time.
    public func toggled() -> Self { isPresented ? wanting(false) : wanting(true).besideOther(false) }

    private func with(_ change: (inout Self) -> Void) -> Self {
        var next = self
        change(&next)
        return next
    }
}
