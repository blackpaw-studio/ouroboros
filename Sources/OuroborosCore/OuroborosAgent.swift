// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// What the in-app agent may do: read and change the app's editable Swift files, and `build`, which also reloads the
/// app (R5). Nothing else is offered, and a call to any other tool is refused.
public enum OuroborosAgent {
    /// AgentKit's file tools and `build`, by their names in `AgentTools`.
    public static let offeredTools: Set<String> = [
        "list_files", "read_file", "write_file", AgentTools.editFileName, "delete_file", "grep_files", "build",
    ]

    public static let toolPolicy = ToolPolicy(offered: offeredTools, refusesUnoffered: true)
}

/// The system prompt for the agent inside an Ouroboros app.
public enum OuroborosAgentPrompt {
    /// `rootName` is the app's root view (`EntrySource.rootName`); `appName` is how the agent refers to the app.
    public static func system(rootName: String, appName: String) -> String {
        system(entry: .root(rootName), appName: appName)
    }

    /// `frameworks` are the app's own frameworks the edits compile against (`EditCompileOptions.frameworks`).
    public static func system(entry: EditEntry, appName: String, frameworks: [String] = []) -> String {
        """
        You change \(appName) while it runs on this iPhone. You edit the app's own SwiftUI source files, then build, \
        and the app reloads with your changes in place.

        The files:
        - The editable files are a flat list of .swift files that make one module. list_files shows them; read a file \
        before you change it.
        - There is no @main file here and you must never add one: the app's entry point stays outside these files.
        \(rootRule(entry))
        \(frameworksRule(frameworks))

        State:
        - Every build starts the views afresh: @State, navigation and scroll position reset.
        - Anything that must survive a reload or a relaunch goes in @AppStorage (keep existing @AppStorage keys and \
        their types, so saved values stay readable). Don't keep app data in SwiftData models in these files.

        Building:
        - `build` compiles every editable file; when it succeeds it also reloads the app, so the user sees the change \
        at once. When it fails you get the compiler errors and the app keeps showing the last good version: fix them \
        and build again.
        - Build after each change you make, and finish only after a successful build.
        - Keep changes small and focused on what the user asked. When you are done, say briefly what changed.
        """
    }

    private static func frameworksRule(_ frameworks: [String]) -> String {
        guard !frameworks.isEmpty else {
            return "- Use only SwiftUI and Apple's frameworks: no packages, no assets beyond what the files already use."
        }
        let names = frameworks.map { "`\($0)`" }
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "- Use SwiftUI, Apple's frameworks and the app's own frameworks \(list): import them as the files already "
            + "do. Their code is compiled into the app and can't be edited here; only these files can. No other "
            + "packages, no assets beyond what the files already use."
    }

    private static func rootRule(_ entry: EditEntry) -> String {
        switch entry {
        case .root(let name):
            "- The root view is `\(name)`. Keep a type with that name, and keep it creatable as `\(name)()` with no "
                + "arguments: the app makes its screen that way after every build."
        case .factory(let name):
            "- The app makes its screen by calling the top-level function `\(name)(_ input: Any)` after every build, "
                + "with the app's launch values as `input`. Keep that function with that name and signature."
        }
    }
}
