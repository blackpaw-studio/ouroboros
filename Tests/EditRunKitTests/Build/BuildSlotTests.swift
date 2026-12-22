// SPDX-License-Identifier: Apache-2.0
import Testing
@testable import EditRunKit

@Suite struct BuildSlotTests {
    /// A slot plus a stream that yields each time a foreground build starts waiting, so tests never sleep or poll.
    private struct Fixture {
        enum Event: Equatable {
            case waits
            case answered(BuildSlot.Acquisition)
        }

        let slot: BuildSlot
        /// One element each time a foreground build starts waiting.
        var waits: AsyncStream<Event> { events }
        private let events: AsyncStream<Event>
        private let log: AsyncStream<Event>.Continuation

        init() {
            let (events, log) = AsyncStream.makeStream(of: Event.self)
            self.events = events
            self.log = log
            slot = BuildSlot(onForegroundWait: { log.yield(.waits) })
        }

        /// Starts a foreground acquire and returns once it is queued behind the preview build.
        func startWaitingForeground() async -> Task<BuildSlot.Acquisition, Never> {
            let waiter = Task { await slot.acquire(.foreground) }
            for await _ in events { break }
            return waiter
        }

        /// What a foreground acquire does first. Unlike awaiting the acquire, this returns even if it wrongly waits.
        func firstEventOfForeground() async -> Event? {
            Task { log.yield(.answered(await slot.acquire(.foreground))) }
            return await events.first { _ in true }
        }
    }

    @Test(.timeLimit(.minutes(1))) func foregroundWaitsForAPreviewBuildToFinish() async throws {
        let fixture = Fixture()
        let preview = try #require(await fixture.slot.acquire(.preview).lease)
        let (events, log) = AsyncStream.makeStream(of: String.self)

        let waiter = await fixture.startWaitingForeground()
        let build = Task {
            let acquisition = await waiter.value
            log.yield("foreground starts")
            log.finish()
            return acquisition
        }
        #expect(await fixture.slot.acquire(.preview) == .busy)
        log.yield("preview ends")
        await fixture.slot.release(preview)

        #expect(await build.value.lease != nil)
        #expect(await events.reduce(into: []) { $0.append($1) } == ["preview ends", "foreground starts"])
    }

    @Test func foregroundAgainstForegroundIsBusyUntilReleased() async throws {
        let slot = BuildSlot()
        let first = try #require(await slot.acquire(.foreground).lease)

        #expect(await slot.acquire(.foreground) == .busy)

        await slot.release(first)
        #expect(await slot.acquire(.foreground).lease != nil)
    }

    @Test(arguments: [BuildSlot.Kind.foreground, .preview])
    func previewNeverTakesAHeldSlot(holder: BuildSlot.Kind) async throws {
        let slot = BuildSlot()
        let held = try #require(await slot.acquire(holder).lease)

        #expect(await slot.acquire(.preview) == .busy)

        await slot.release(held)
        #expect(await slot.acquire(.preview).lease != nil)
    }

    @Test(.timeLimit(.minutes(1))) func previewNeverJumpsAWaitingForegroundBuild() async throws {
        let fixture = Fixture()
        let preview = try #require(await fixture.slot.acquire(.preview).lease)
        let waiter = await fixture.startWaitingForeground()

        #expect(await fixture.slot.acquire(.preview) == .busy)
        await fixture.slot.release(preview)
        // The waiter may not have resumed yet; the slot must already be its own.
        #expect(await fixture.slot.acquire(.preview) == .busy)

        let foreground = try #require(await waiter.value.lease)
        await fixture.slot.release(foreground)
        #expect(await fixture.slot.acquire(.preview).lease != nil)
    }

    @Test(.timeLimit(.minutes(1))) func cancelledWaiterFreesItsPlace() async throws {
        let fixture = Fixture()
        let preview = try #require(await fixture.slot.acquire(.preview).lease)
        let cancelled = await fixture.startWaitingForeground()

        cancelled.cancel()
        #expect(await cancelled.value == .cancelled)

        let next = await fixture.startWaitingForeground()
        await fixture.slot.release(preview)
        #expect(await next.value.lease != nil)
    }

    @Test(.timeLimit(.minutes(1))) func taskCancelledBeforeItWaitsNeverTakesAPlace() async throws {
        let fixture = Fixture()
        let preview = try #require(await fixture.slot.acquire(.preview).lease)

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await fixture.slot.acquire(.foreground)
        }
        #expect(await cancelled.value == .cancelled)

        let next = await fixture.startWaitingForeground()
        await fixture.slot.release(preview)
        #expect(await next.value.lease != nil)
    }

    @Test(.timeLimit(.minutes(1))) func twoWaitersGiveOneWinnerAndOneBusy() async throws {
        let fixture = Fixture()
        let preview = try #require(await fixture.slot.acquire(.preview).lease)

        let first = await fixture.startWaitingForeground()
        // Required: a second waiter could have taken the first one's place, and the first would never be answered.
        try #require(await fixture.firstEventOfForeground() == .answered(.busy))

        await fixture.slot.release(preview)
        #expect(await first.value.lease != nil)
    }

    @Test func releasingTwiceDoesNotFreeTheNextBuild() async throws {
        let slot = BuildSlot()
        let first = try #require(await slot.acquire(.foreground).lease)
        await slot.release(first)
        _ = try #require(await slot.acquire(.foreground).lease)

        await slot.release(first)

        #expect(await slot.acquire(.preview) == .busy)
    }

    // MARK: Holding the slot around a build

    @Test(.timeLimit(.minutes(1))) func aBuildThatWaitedForAPreviewRunsOnlyAfterItEnds() async throws {
        let fixture = Fixture()
        let preview = try #require(await fixture.slot.acquire(.preview).lease)
        let (events, log) = AsyncStream.makeStream(of: String.self)

        let run = Task { await fixture.slot.withSlot(.foreground) { log.yield("run builds"); log.finish(); return 7 } }
        for await _ in fixture.waits { break }
        log.yield("preview ends")
        await fixture.slot.release(preview)

        #expect(await run.value == .ran(7))
        #expect(await events.reduce(into: []) { $0.append($1) } == ["preview ends", "run builds"])
        #expect(await fixture.slot.acquire(.foreground).lease != nil, "the slot is free once the build returns")
    }

    @Test(.timeLimit(.minutes(1))) func aSecondForegroundBuildIsBusyWhileTheFirstRuns() async throws {
        let slot = BuildSlot()
        let (started, begin) = AsyncStream.makeStream(of: Void.self)
        let (finish, end) = AsyncStream.makeStream(of: Void.self)
        let first = Task { await slot.withSlot(.foreground) { begin.yield(); for await _ in finish { break } } }
        for await _ in started { break }

        #expect(await slot.withSlot(.foreground) { 1 } == .busy)

        end.yield()
        _ = await first.value
        #expect(await slot.withSlot(.foreground) { 2 } == .ran(2))
    }

    /// The race the lease exists for: the slot is handed to a waiting build, and its task is cancelled before it wakes.
    /// It still holds the slot then, and ending its build must free it.
    @Test(.timeLimit(.minutes(1))) func aBuildCancelledAfterTheHandoffStillFreesTheSlot() async throws {
        let fixture = Fixture()
        let preview = try #require(await fixture.slot.acquire(.preview).lease)
        let waiter = Task { await fixture.slot.withSlot(.foreground) { 1 } }
        for await _ in fixture.waits { break }

        await fixture.slot.release(preview) // the handoff: the waiter holds the slot from here
        waiter.cancel()
        let turn = await waiter.value

        #expect(turn == .ran(1) || turn == .cancelled, "whichever won the race, nothing is left held")
        #expect(await fixture.slot.acquire(.foreground).lease != nil)
    }

    @Test(.timeLimit(.minutes(1))) func aBuildCancelledWhileWaitingNeverRunsAndLeavesTheSlotToTheNext() async throws {
        let fixture = Fixture()
        let preview = try #require(await fixture.slot.acquire(.preview).lease)
        let waiter = Task { await fixture.slot.withSlot(.foreground) { Issue.record("ran"); return 1 } }
        for await _ in fixture.waits { break }

        waiter.cancel()
        #expect(await waiter.value == .cancelled)
        await fixture.slot.release(preview)
        #expect(await fixture.slot.withSlot(.foreground) { 3 } == .ran(3))
    }
}
