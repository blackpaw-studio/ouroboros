// SPDX-License-Identifier: Apache-2.0
import Foundation

/// What the person reads about the check.
public enum IsolationCopy {
    /// Why web access and packages are off, for Settings. The first is for a check that couldn't tell and for one not finished yet.
    public static let offUntilConfirmed = "Web access and packages are off until this app has confirmed that your calculator's code can't reach your AI key. It checks each time the calculator opens."
    public static let offWhileExposed = "Web access and packages are off, because your calculator's code could reach your AI key."
    public static let isExposed = "Your calculator's code could reach your AI key, so it wasn't opened."
    /// For a new version given up while it waited for Open (`IsolationCheck.givenUp`): nothing was tried.
    public static let givenUpTitle = "The new version wasn't opened"
    public static let givenUpDetail = "Your calculator's code could reach your AI key, so the change was undone. Your request is saved. Try it again after you re-sign the app."

    /// The screen shown in place of the calculator. The names are SideStore's own (0.6.4).
    public static let title = "Your calculator wasn't opened"
    public static let detail = "SideStore signed this app in a way that lets your calculator's code reach your AI key and signing certificate. Signing it again fixes that and keeps your calculator, its versions and your key."
    /// In order, and enough by themselves. Without the first, Resign uses the same profile again and doesn't ask.
    public static let steps = [
        "In SideStore's settings, under User Customizations, turn on Customize App Extensions.",
        "In My Apps, touch and hold Ouroboros and choose Resign.",
        "Choose \u{201C}Keep App Extensions (Register App ID for Each Extension)\u{201D}.",
        "When it's done, open Ouroboros.",
    ]
    public static let help = "If Resign fails, your free Apple ID may have used this week's 10 new App IDs: try again in a few days. Newer SideStore calls the setting Customize Extensions: choose Prompt User. Don't delete Ouroboros: that deletes your calculator."
    public static let checkAgain = "Check again"
}
