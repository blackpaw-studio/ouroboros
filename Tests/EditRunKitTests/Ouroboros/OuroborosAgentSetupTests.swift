// SPDX-License-Identifier: Apache-2.0
@testable import AgentKit
import Testing
import Foundation
@testable import EditRunKit

/// Ouroboros's values for the agent's general settings. The names must stay 0.3's, or an update loses the person's saved
/// keys, links and background registration.
@Suite struct OuroborosAgentSetupTests {
    static let everyAccess: [OutsideAccess] = [.off, .keep, .on(webSearch: false), .on(webSearch: true), .repair]

    @Test func identityMatches03() {
        let identity = OuroborosAgentSetup.identity
        #expect(identity == .ouroboros)
        #expect(identity.appName == "Ouroboros")
        #expect(identity.linkScheme == "ouroboros")
        #expect(identity.linkHost == "agent")
        #expect(identity.backgroundTaskFallbackPrefix == "studio.blackpaw.ouroboros.agent.")
        #expect(identity.logSubsystem == "studio.blackpaw.ouroboros")
        #expect(identity.webUserAgent == "Ouroboros/1")
        #expect(identity.keychainServicePrefix == "studio.blackpaw.ouroboros")
        #expect(Self.keychainNames.map(identity.keychainService) == [
            "studio.blackpaw.ouroboros.anthropic", "studio.blackpaw.ouroboros.brave-search", "studio.blackpaw.ouroboros.openai",
            "studio.blackpaw.ouroboros.deepseek", "studio.blackpaw.ouroboros.openrouter", "studio.blackpaw.ouroboros.github",
            "studio.blackpaw.ouroboros.custom",
        ])
    }

    /// What `KeychainKeyStore` (app target) passes to `keychainService(_:)`, in its order.
    static let keychainNames = ["anthropic", "brave-search", "openai", "deepseek", "openrouter", "github", "custom"]

    /// Given Ouroboros's identity, the kit makes 0.3's links, IDs and words.
    @Test func theKitMakes03sNamesFromIt() throws {
        let identity = OuroborosAgentSetup.identity
        let id = try #require(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        let link = AgentDeepLink.url(projectID: id, identity: identity)
        #expect(link.absoluteString == "ouroboros://agent/6F9619FF-8B86-D011-B42D-00C04FC964FF")
        #expect(AgentDeepLink.projectID(from: link, identity: identity) == id)
        #expect(AgentNotificationPolicy(projectID: id, projectName: "Calc", identity: identity).identity == identity)
        #expect(BackgroundIdentifiers.prefix(bundleID: nil, identity: identity) == "studio.blackpaw.ouroboros.agent.")
        #expect(AgentBackgroundNote.text(for: .registrationRefused, identity: identity)?.contains("Keep Ouroboros open") == true)
    }

    /// Run links keep 0.3's form, which home-screen shortcuts made by 0.3 still use.
    @Test func runLinksAre03s() throws {
        let id = try #require(UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF"))
        #expect(RunLink.url(projectID: id).absoluteString == "ouroboros://run/6F9619FF-8B86-D011-B42D-00C04FC964FF")
        #expect(RunLink.projectID(from: URL(string: "ouroboros://run/6F9619FF-8B86-D011-B42D-00C04FC964FF")!) == id)
    }

    @Test(arguments: everyAccess)
    func policyPassesStrictCheck(outside: OutsideAccess) {
        #expect(StrictToolCheck.problems(for: OuroborosAgentSetup.policy(outside: outside)) == [])
    }

    @Test(arguments: everyAccess)
    func thePolicyOffersThePromptsToolsAndRefusesTheRest(outside: OutsideAccess) {
        let policy = OuroborosAgentSetup.policy(outside: outside)
        #expect(policy.offered == Set(OuroborosPrompt.toolNames(outside: outside)))
        #expect(policy.refusesUnoffered)
        #expect(policy.readOnlyPathPrefixes == ["Tests/"], "a restore doesn't cover the test files")
        #expect(policy.maxAddressBytes == 300)
        #expect(policy.staleness == StalenessRules(sameBytesAssetIsChange: false, buildSettingMakesStale: true, addedPackageMakesStale: true))
    }

    @Test(arguments: everyAccess)
    func thePrefixCarriesThePolicyAndTheCalculatorsWords(outside: OutsideAccess) {
        let prefix = OuroborosAgentSetup.prefix(minOS: "18.0", outside: outside)
        #expect(prefix.policy == OuroborosAgentSetup.policy(outside: outside))
        #expect(Set(prefix.tools.map(\.name)) == Set(OuroborosPrompt.toolNames(outside: outside)))
        #expect(prefix.system == OuroborosPrompt.system(minOS: "18.0", outside: outside))
        #expect(prefix.prompt.seedLead == "Change the existing calculator as follows. Keep everything else as it is:")
    }

    @Test func theStoreReservesTheHostSourceAndKeepsTheCalculatorsTemplateName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("OuroborosSetup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = OuroborosAgentSetup.store(root: root)
        #expect(store.reservedFileNames == [OuroborosHost.fileName])
        #expect(throws: ProjectStoreError.self) {
            try store.create(name: "Calculator", template: .supplied, files: [("App.swift", ""), (OuroborosHost.fileName, "")])
        }
        let project = try store.create(name: "Calculator", template: .supplied, files: [("App.swift", "")])
        let manifest = try String(contentsOf: store.directory(project.id).appendingPathComponent(ProjectStore.manifestName), encoding: .utf8)
        #expect(manifest.contains(#""template" : "calculator""#), "0.3 reads it back")
        #expect(try store.load(project.id).template == .supplied, "and so does this version")
        #expect(throws: DecodingError.self, "a store without the name can't read it, as before") {
            try ProjectStore(root: root).load(project.id)
        }
    }

    @Test func packageMessagesAre03s() {
        let wording = OuroborosAgentSetup.packageWording
        #expect(PackagePinsError(.busy, wording: wording).errorDescription
            == "A package this calculator uses couldn't be downloaded right now. Try again later.")
        #expect(PackagePinsError(.gone, wording: wording).errorDescription
            == "A package this calculator uses isn't available any more, so the calculator can't be built with it.")
        #expect(PackagePinsError(.unreadableList, wording: wording).errorDescription == "The list of packages this calculator uses can't be read.")
    }

    /// The web-search key screen says what 0.3 said: the calculator calls the agent the AI and has no chats.
    @Test func theWebSearchScreenIsWordedAs03() {
        let spec = OuroborosAgentSetup.searchKeyScreen(offReason: nil)
        #expect(spec.removeMessage == "The AI won't be able to search the web for your changes.")
        #expect(spec.footer == "Sent only to api.search.brave.com. With a key, the AI can search the web when a change needs it.")
        #expect(OuroborosAgentSetup.searchKeyScreen(offReason: "Off for now.").footer == "Sent only to api.search.brave.com. Off for now.")
        #expect(spec.title == KeyScreenSpec.for(.braveSearch).title)
    }
}
