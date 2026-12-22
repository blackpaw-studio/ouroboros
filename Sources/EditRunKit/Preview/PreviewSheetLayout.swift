// SPDX-License-Identifier: Apache-2.0
/// The iPhone's preview sheet and the code above it, in points from the top of the screen. At the medium size the keyboard
/// would cover all but a strip of the preview, and the sheet the lines being typed, so typing gives the sheet a size of
/// its own that shares what the keyboard leaves.
public struct PreviewSheetLayout: Equatable, Sendable {
    public enum Size: Equatable, Sendable {
        case medium, large
        /// While the keyboard is up for the editor.
        case typing
    }

    /// Less code than this above the sheet isn't worth shrinking the preview for: about four lines.
    public static let minimumCode = 88.0
    /// The sheet's part of what the keyboard leaves. Over half, because the pane's header is in it.
    private static let previewShare = 0.58
    private static let lineGap = 8.0

    private var chosen = Size.medium
    private var isTyping = false
    private var isShown = false

    public init() {}

    public var size: Size { isTyping && chosen == .medium ? .typing : chosen }
    /// The sheet was made large over the editor while typing in it: the keyboard has nothing left to type into. With the
    /// sheet away the keyboard is someone else's, the agent's chat's for one.
    public var endsTyping: Bool { isShown && isTyping && chosen == .large }

    public func typing(_ isTyping: Bool) -> Self { with { $0.isTyping = isTyping } }
    /// The user dragged the sheet. The typing size comes and goes by itself and is never a choice.
    public func chose(_ size: Size) -> Self { size == .typing ? self : with { $0.chosen = size } }
    public func shown() -> Self { with { $0.isShown = true } }
    /// Out of the way of another sheet, to come back at the size it had.
    public func hidden() -> Self { with { $0.isShown = false } }
    /// Closed, or turned into a column. The next sheet starts at medium: a large one would cover the code being typed.
    public func closed() -> Self { hidden().chose(.medium) }
    /// Small enough to see the line the editor is about to show.
    public func revealingEditor() -> Self { chose(.medium) }

    /// How tall the sheet is while typing; nil when the keyboard leaves no room for both.
    public static func typingHeight(editorTop: Double, keyboardTop: Double, screenBottom: Double) -> Double? {
        let room = keyboardTop - editorTop
        let code = room * (1 - previewShare)
        guard code >= minimumCode else { return nil }
        return screenBottom - (editorTop + code)
    }

    /// How much of the editor's bottom to keep lines out of: what the sheet covers and a gap, so the cursor's line doesn't
    /// touch the sheet.
    public static func editorInset(editorBottom: Double, sheetTop: Double) -> Double {
        let covered = editorBottom - sheetTop
        return covered > 0 ? covered + lineGap : 0
    }

    private func with(_ change: (inout Self) -> Void) -> Self {
        var next = self
        change(&next)
        return next
    }
}
