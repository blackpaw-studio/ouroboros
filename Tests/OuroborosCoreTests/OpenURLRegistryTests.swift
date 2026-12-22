// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import OuroborosCore

@MainActor
struct OpenURLRegistryTests {
    private let url = URL(string: "app://certificate?cert=a")!

    @Test func aURLNobodyClaimsIsNotHandled() {
        let registry = OpenURLRegistry()
        registry.register { _ in false }

        #expect(!registry.handle(url))
    }

    @Test func aURLWithNoHandlersIsNotHandled() {
        #expect(!OpenURLRegistry().handle(url))
    }

    @Test func theNewestHandlerGetsFirstRefusalAndTheFirstClaimStopsTheSearch() {
        let registry = OpenURLRegistry()
        var calls: [String] = []
        registry.register { _ in calls.append("old"); return true }
        registry.register { _ in calls.append("new"); return true }

        #expect(registry.handle(url))
        #expect(calls == ["new"])
    }

    @Test func aDecliningHandlerLeavesTheURLToTheOlderOne() {
        let registry = OpenURLRegistry()
        var claimed: [URL] = []
        registry.register { claimed.append($0); return true }
        registry.register { _ in false }

        #expect(registry.handle(url))
        #expect(claimed == [url])
    }

    @Test func aCancelledHandlerIsNeverCalledAgain() {
        let registry = OpenURLRegistry()
        var calls = 0
        let registration = registry.register { _ in calls += 1; return true }
        registration.cancel()

        #expect(!registry.handle(url))
        #expect(calls == 0)
    }

    @Test func aURLThatArrivesBeforeAnyHandlerIsOfferedOnceToTheFirstHandlerToRegister() {
        let registry = OpenURLRegistry()
        #expect(!registry.handle(url))

        var first: [URL] = []
        var second: [URL] = []
        registry.register { first.append($0); return true }
        registry.register { second.append($0); return true }

        #expect(first == [url])
        #expect(second.isEmpty)
    }

    @Test func aURLNobodyClaimedWhileAHandlerExistedIsNotKeptForALaterOne() {
        let registry = OpenURLRegistry()
        registry.register { _ in false }
        registry.handle(url)

        var later: [URL] = []
        registry.register { later.append($0); return true }

        #expect(later.isEmpty)
    }

    @Test func onlyTheMostRecentEarlyURLsAreKept() {
        let registry = OpenURLRegistry()
        let urls = (0..<20).map { URL(string: "app://certificate?n=\($0)")! }
        urls.forEach { registry.handle($0) }

        var seen: [URL] = []
        registry.register { seen.append($0); return false }

        #expect(seen == Array(urls.suffix(OpenURLRegistry.maxHeldURLs)))
    }
}
