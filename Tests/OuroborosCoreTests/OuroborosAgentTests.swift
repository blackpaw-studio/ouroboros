// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Testing
@testable import OuroborosCore

struct OuroborosAgentTests {
    @Test func thePolicyOffersOnlyTheFileToolsAndBuild() {
        let policy = OuroborosAgent.toolPolicy

        #expect(policy.offered == ["list_files", "read_file", "write_file", "edit_file", "delete_file", "grep_files", "build"])
        #expect(policy.refusesUnoffered)
    }

    @Test func thePolicyNamesOnlyRealToolsAndFitsTheStrictLimits() {
        #expect(StrictToolCheck.problems(for: OuroborosAgent.toolPolicy) == [])
    }

    @Test func thePolicyOffersNoToolBeyondItsOwnList() {
        let offered = OuroborosAgent.toolPolicy.tools(from: AgentTools.specs(webSearch: true, buildAvailable: true)).map(\.name)

        #expect(Set(offered) == OuroborosAgent.toolPolicy.offered)
    }

    @Test func thePromptKeepsTheRootViewAndSaysBuildReloads() {
        let prompt = OuroborosAgentPrompt.system(rootName: "ContentView", appName: "SelfEditing Demo")

        #expect(prompt.contains("ContentView()"))
        #expect(prompt.contains("@main"))
        #expect(prompt.contains("@AppStorage"))
        #expect(prompt.contains("build"))
        #expect(prompt.contains("reload"))
        #expect(prompt.contains("SelfEditing Demo"))
    }

    /// An app whose root needs its launch values keeps its entry function instead of a root made with no arguments.
    @Test func aFactoryPromptKeepsTheEntryFunction() {
        let prompt = OuroborosAgentPrompt.system(entry: .factory("selfEditingRoot"), appName: "Example App")

        #expect(prompt.contains("selfEditingRoot(_ input: Any)"))
        #expect(!prompt.contains("selfEditingRoot()"))
        #expect(OuroborosAgentPrompt.system(entry: .root("ContentView"), appName: "Demo")
                == OuroborosAgentPrompt.system(rootName: "ContentView", appName: "Demo"))
    }

    /// The edits compile against the app's own frameworks: the agent may import them but can't change them.
    @Test func anAppWithFrameworksNamesThemAsImportableButNotEditable() {
        let prompt = OuroborosAgentPrompt.system(entry: .factory("selfEditingRoot"), appName: "Example App",
                                              frameworks: ["API", "Utilities", "CommonUI"])

        #expect(prompt.contains("`API`, `Utilities` and `CommonUI`"))
        #expect(prompt.contains("can't be edited"))
        #expect(!prompt.contains("Use only SwiftUI and Apple's frameworks"))
        #expect(OuroborosAgentPrompt.system(entry: .root("ContentView"), appName: "Demo", frameworks: [])
                == OuroborosAgentPrompt.system(rootName: "ContentView", appName: "Demo"))
    }

    @Test func thePromptNeverOffersToolsThePolicyRefuses() {
        let prompt = OuroborosAgentPrompt.system(rootName: "ContentView", appName: "Demo")

        for refused in ["run", "set_app_icon", "add_package", "web_search", "write_asset"] {
            #expect(!prompt.contains("`\(refused)`"), "the prompt mentions \(refused)")
        }
    }
}
