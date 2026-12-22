// SPDX-License-Identifier: Apache-2.0
import AgentKit
import Foundation

/// The agent settings an Ouroboros edit runs with. The prompt, the tools and the policy all follow from one `OutsideAccess`,
/// so they can't disagree.
public enum OuroborosAgentSetup {
    /// What an edit may do: only the prompt's tools, nothing written under `Tests/` (a restore covers the sources, not the
    /// tests), short web addresses, and a build again after a setting or a package changes.
    public static func policy(outside: OutsideAccess) -> ToolPolicy {
        ToolPolicy(offered: Set(OuroborosPrompt.toolNames(outside: outside)), refusesUnoffered: true,
                   readOnlyPathPrefixes: [BuildMode.testsFolder + "/"], maxAddressBytes: longestAddress,
                   staleness: StalenessRules(sameBytesAssetIsChange: false, buildSettingMakesStale: true, addedPackageMakesStale: true))
    }

    /// The longest web address an edit may ask for, in bytes. Short things still fit.
    static let longestAddress = 300

    /// The prefix of every request of an edit. `minOS` is the resolved deployment target, when known.
    ///
    /// Accepted limit: the policy isn't stored with a thread, so a prefix reloaded from a saved thread has the default
    /// policy. That is fine because the host makes a fresh prefix for every edit and never resumes a thread.
    public static func prefix(minOS: String? = nil, outside: OutsideAccess = .off) -> AgentPrefix {
        let policy = policy(outside: outside), prompt = prompt(minOS: minOS, outside: outside)
        return AgentPrefix(system: prompt.system(false, .unspecified), tools: policy.tools(from: AgentTools.specs(webSearch: true)),
                           policy: policy, prompt: prompt)
    }

    /// The instructions of an edit: the calculator's prompt, and a first message that asks for a change.
    public static func prompt(minOS: String? = nil, outside: OutsideAccess = .off) -> AgentPromptConfig {
        AgentPromptConfig(system: { _, _ in OuroborosPrompt.system(minOS: minOS, outside: outside) }, seedLead: OuroborosPrompt.seedLead)
    }

    /// Any key screen, worded as 0.3 words the web-search one: the calculator calls the agent the AI and has no chats.
    /// `offReason`: why the AI can't search now, whatever key there is.
    public static func keyScreen(_ kind: KeyScreenKind, offReason: String?) -> KeyScreenSpec {
        KeyScreenSpec.for(kind, searchRemove: "The AI won't be able to search the web for your changes.",
                          searchFooter: { "Sent only to \($0). \(offReason ?? "With a key, the AI can search the web when a change needs it.")" })
    }

    /// The web-search key screen, as 0.3 words it.
    public static func searchKeyScreen(offReason: String?) -> KeyScreenSpec { keyScreen(.braveSearch, offReason: offReason) }

    /// The names every agent part of the app uses.
    public static let identity = AgentIdentity.ouroboros

    /// The host source every build adds: no project file may take its name.
    public static let reservedFileNames = [OuroborosHost.fileName]
    /// 0.3 saved the calculator's template as this, and still reads only this.
    public static let suppliedTemplateName = "calculator"
    /// How package messages name the calculator, as 0.3 words them.
    public static let packageWording = PackagePinsWording(thisApp: "this calculator", theApp: "the calculator")

    /// The project store the app uses: it keeps the host source's name and saves the calculator's template as 0.3 did.
    /// Every store the app makes comes from here: one made any other way can't read the calculator's manifest.
    public static func store(root: URL, didChangeProjects: @escaping @Sendable () -> Void = {},
                             defaultSDKVersion: @escaping @Sendable () -> String = { BuildSettings.legacySDKVersion }) -> ProjectStore {
        ProjectStore(root: root, didChangeProjects: didChangeProjects, defaultSDKVersion: defaultSDKVersion,
                     reservedFileNames: reservedFileNames, suppliedTemplateName: suppliedTemplateName)
    }
}

extension AgentIdentity {
    /// The names Ouroboros goes by. They must stay what 0.3 shipped: a change loses saved keys, open links and background
    /// registration. Pinned by `OuroborosAgentSetupTests.identityMatches03`.
    public static let ouroboros = AgentIdentity(appName: "Ouroboros", linkScheme: "ouroboros", linkHost: "agent",
                                                backgroundTaskFallbackPrefix: "studio.blackpaw.ouroboros.agent.",
                                                logSubsystem: "studio.blackpaw.ouroboros", webUserAgent: "Ouroboros/1",
                                                keychainServicePrefix: "studio.blackpaw.ouroboros")
}
