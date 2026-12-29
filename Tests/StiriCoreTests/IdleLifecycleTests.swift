import Foundation
import Testing
@testable import StiriCore

/// Switches a stub between "pages hang until cancelled" and "pages answer at once".
final class StubMode: @unchecked Sendable {
    private let lock = NSLock()
    private var _slow = true
    var slow: Bool {
        get { lock.withLock { _slow } }
        set { lock.withLock { _slow = newValue } }
    }
}

/// Zero-CPU idle: the author enrichment queue pauses, cancels and resumes cleanly, never polls.
@Suite("Idle: author enrichment pause / resume")
struct EnrichmentIdleTests {
    static func makeService(mode: StubMode) throws -> (AuthorEnrichmentService, RouteStub, ArticleStore) {
        let (store, _) = try AuthorPipelineTests.makeStore()
        let stub = RouteStub { url in
            if mode.slow {
                // Hangs like a slow outlet; returns early only when cancelled.
                try? await Task.sleep(for: .seconds(30))
            }
            let index = Int(url.split(separator: "-")[1]) ?? 0
            return (200, AuthorPipelineTests.page(author: "Reporter Ionescu\(String(repeating: "a", count: index % 3 + 1))"))
        }
        let service = AuthorEnrichmentService(client: stub, store: store, maxConcurrent: 4, perArticleTimeout: .seconds(60),
                                              batchSize: 8, flushInterval: .milliseconds(20), gate: .roomy())
        return (service, stub, store)
    }

    /// Waits (bounded) until `condition` holds; for observing work started on another task.
    static func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<200 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    @Test("pause() cancels in-flight author requests at once and keeps them queued (front first)")
    func pauseCancelsInFlight() async throws {
        let mode = StubMode()
        let (service, stub, store) = try Self.makeService(mode: mode)
        let articles = (0..<10).map { AuthorPipelineTests.proTV($0) }
        #expect(await service.enqueue(articles, priority: .background) == 10)

        let drain = Task { await service.drain { _ in } }
        #expect(await Self.eventually { stub.requestCount == 4 })
        #expect(await service.isRunning)

        let clock = ContinuousClock()
        let started = clock.now
        await service.pause()
        await drain.value
        // Requests sleeping for 30 s were cut off immediately.
        #expect(started.duration(to: clock.now) < .seconds(3))
        #expect(await service.isPaused)
        #expect(!(await service.isRunning))
        // Nothing was lost or marked as checked: all ten are still queued, the four that were in
        // flight first, in their original order.
        let pending = await service.pendingIDs
        #expect(pending.count == 10)
        #expect(Set(pending.prefix(4)) == Set(articles.prefix(4).map(\.id)))
        #expect(await store.checkedAuthorIDs(among: articles.map(\.id)).isEmpty)
        #expect(stub.requestCount == 4)
    }

    @Test("A paused service never starts a drain and never fetches; an empty queue returns at once")
    func noBusyLoopWhilePausedOrEmpty() async throws {
        let mode = StubMode()
        mode.slow = false
        let (service, stub, _) = try Self.makeService(mode: mode)
        let clock = ContinuousClock()

        // Empty queue: returns immediately, nothing running afterwards.
        var started = clock.now
        await service.drain { _ in }
        #expect(started.duration(to: clock.now) < .milliseconds(500))
        #expect(!(await service.isRunning))
        #expect(!(await service.hasPendingWork))

        // Paused: enqueue still works (the queue survives), drain refuses to run.
        await service.pause()
        await service.enqueue((0..<6).map { AuthorPipelineTests.proTV($0) }, priority: .background)
        started = clock.now
        for _ in 0..<50 { await service.drain { _ in } }
        #expect(started.duration(to: clock.now) < .milliseconds(500))
        #expect(stub.requestCount == 0)
        #expect(await service.pendingIDs.count == 6)
        #expect(await service.hasPendingWork)
        #expect(!(await service.isRunning))
    }

    @Test("resume() + drain finish exactly the remaining unchecked URLs, then stop")
    func resumeFinishesRemaining() async throws {
        let mode = StubMode()
        let (service, stub, store) = try Self.makeService(mode: mode)
        let articles = (0..<12).map { AuthorPipelineTests.proTV($0) }
        await service.enqueue(articles, priority: .background)

        let first = Task { await service.drain { _ in } }
        #expect(await Self.eventually { stub.requestCount == 4 })
        await service.pause()
        await first.value
        #expect(await service.pendingIDs.count == 12)

        mode.slow = false
        await service.resume()
        let log = Log()
        await service.drain { batch in await log.add(batch) }
        #expect(await log.all.count == 12)
        #expect(await service.pendingIDs.isEmpty)
        #expect(!(await service.hasPendingWork))
        #expect(!(await service.isRunning))
        #expect(await store.checkedAuthorIDs(among: articles.map(\.id)).count == 12)
        // The four interrupted reads were fetched once more; no URL a third time.
        #expect(stub.requestCount == 16)
        #expect(Set(stub.requested).count == 12)

        // Same session: every URL is known now, nothing is queued or fetched again.
        #expect(await service.enqueue(articles, priority: .visible) == 0)
        await service.drain { _ in }
        #expect(stub.requestCount == 16)
    }

    @Test("Cancelling the task running drain also stops in-flight reads and keeps the queue")
    func cancellingCallerPauses() async throws {
        let mode = StubMode()
        let (service, stub, _) = try Self.makeService(mode: mode)
        await service.enqueue((0..<5).map { AuthorPipelineTests.proTV($0) }, priority: .background)
        let drain = Task { await service.drain { _ in } }
        #expect(await Self.eventually { stub.requestCount == 4 })
        drain.cancel()
        await drain.value
        #expect(!(await service.isRunning))
        #expect(await service.pendingIDs.count == 5)
    }

    @Test("Late pause / resume calls never override newer ones (epochs)")
    func orderedPauseResume() async throws {
        let (service, _, _) = try Self.makeService(mode: StubMode())
        await service.setPaused(true, epoch: 3)
        await service.setPaused(false, epoch: 4)
        // A pause sent earlier from another task arrives late: ignored.
        await service.setPaused(true, epoch: 2)
        #expect(!(await service.isPaused))
        await service.setPaused(true, epoch: 5)
        #expect(await service.isPaused)
    }

    @Test("A second drain waits for the running one instead of fetching twice")
    func secondDrainWaits() async throws {
        let mode = StubMode()
        mode.slow = false
        let (service, stub, _) = try Self.makeService(mode: mode)
        await service.enqueue((0..<20).map { AuthorPipelineTests.proTV($0) }, priority: .background)
        async let a: Void = service.drain { _ in }
        async let b: Void = service.drain { _ in }
        _ = await (a, b)
        #expect(stub.requestCount == 20)
        #expect(Set(stub.requested).count == 20)
        #expect(await service.pendingIDs.isEmpty)
    }
}

@Suite("Idle: visibility, debounce, refresh catch-up and alert schedule")
struct IdlePolicyTests {
    @Test("Idle when minimized / closed / occluded, hidden, or the Mac or displays sleep")
    func visibility() {
        #expect(!AppVisibility(visibleWindowCount: 1).isIdle)
        #expect(AppVisibility(visibleWindowCount: 0).isIdle)
        #expect(AppVisibility(isHidden: true, visibleWindowCount: 1).isIdle)
        #expect(AppVisibility(visibleWindowCount: 2, isSystemAsleep: true).isIdle)
        #expect(AppVisibility(visibleWindowCount: 1, areDisplaysAsleep: true).isIdle)
    }

    @Test("Only occlusion is debounced (1.5 s); minimize, hide, close, sleep and every restore are immediate")
    func debounce() {
        #expect(IdleDebounce.delay(currentlyIdle: false, becomesIdle: true, trigger: .occlusionChanged) == .milliseconds(1500))
        for trigger: IdleTrigger in [.minimized, .hidden, .windowClosed, .systemWillSleep, .displaysDidSleep, .evaluate] {
            #expect(IdleDebounce.delay(currentlyIdle: false, becomesIdle: true, trigger: trigger) == nil)
        }
        for trigger: IdleTrigger in [.deminiaturized, .unhidden, .occlusionChanged, .systemDidWake, .displaysDidWake] {
            #expect(IdleDebounce.delay(currentlyIdle: true, becomesIdle: false, trigger: trigger) == nil)
        }
        // Already idle, or staying active: nothing to wait for.
        #expect(IdleDebounce.delay(currentlyIdle: true, becomesIdle: true, trigger: .occlusionChanged) == nil)
        #expect(IdleDebounce.delay(currentlyIdle: false, becomesIdle: false, trigger: .occlusionChanged) == nil)
    }

    @Test("Catch-up on restore only when the interval elapsed, never twice within the cooldown")
    func catchUp() {
        let now = Date(timeIntervalSince1970: 1_797_152_400)
        let policy = RefreshCatchUpPolicy(interval: 30 * 60, cooldown: 60)
        // Minimized for 10 minutes of a 30-minute interval: not due.
        #expect(!policy.isRefreshDue(lastRefreshAt: now.addingTimeInterval(-10 * 60), lastCatchUpAt: nil, now: now))
        // Minimized for 45 minutes: due.
        #expect(policy.isRefreshDue(lastRefreshAt: now.addingTimeInterval(-45 * 60), lastCatchUpAt: nil, now: now))
        // Exactly the interval: due.
        #expect(policy.isRefreshDue(lastRefreshAt: now.addingTimeInterval(-30 * 60), lastCatchUpAt: nil, now: now))
        // Never refreshed: due.
        #expect(policy.isRefreshDue(lastRefreshAt: nil, lastCatchUpAt: nil, now: now))
        // Rapid minimize / restore: a catch-up 20 s ago blocks another one.
        #expect(!policy.isRefreshDue(lastRefreshAt: now.addingTimeInterval(-45 * 60), lastCatchUpAt: now.addingTimeInterval(-20), now: now))
        #expect(policy.isRefreshDue(lastRefreshAt: now.addingTimeInterval(-45 * 60), lastCatchUpAt: now.addingTimeInterval(-61), now: now))
        // Manual refresh only: never due, and no timer.
        let manual = RefreshCatchUpPolicy(interval: nil)
        #expect(!manual.isRefreshDue(lastRefreshAt: nil, lastCatchUpAt: nil, now: now))
        #expect(manual.nextFireDelay(lastRefreshAt: now, now: now) == nil)
    }

    @Test("The re-armed timer fires for the rest of the interval, never more than one interval away")
    func nextFire() {
        let now = Date(timeIntervalSince1970: 1_797_152_400)
        let policy = RefreshCatchUpPolicy(interval: 15 * 60)
        #expect(policy.nextFireDelay(lastRefreshAt: now.addingTimeInterval(-5 * 60), now: now) == TimeInterval(10 * 60))
        #expect(policy.nextFireDelay(lastRefreshAt: now.addingTimeInterval(-20 * 60), now: now) == TimeInterval(0))
        #expect(policy.nextFireDelay(lastRefreshAt: nil, now: now) == TimeInterval(15 * 60))
        // A clock set back never pushes the timer beyond one interval.
        #expect(policy.nextFireDelay(lastRefreshAt: now.addingTimeInterval(3600), now: now) == TimeInterval(15 * 60))
    }

    @Test("Background alert timer: none by default; Low Power Mode skips it only when not active")
    func alertSchedule() {
        func make(alerts: Bool = true, every: TimeInterval? = 900, lowPower: Bool = false,
                  _ activity: ActivityState, autoRefresh: Bool) -> BackgroundAlertSchedule? {
            BackgroundAlertSchedule.make(alertsEnabled: alerts, checkInterval: every, lowPowerMode: lowPower,
                                         activity: activity, autoRefreshOn: autoRefresh)
        }
        #expect(make(alerts: false, .deepIdle, autoRefresh: true) == nil)
        #expect(make(every: nil, .deepIdle, autoRefresh: true) == nil)
        // Invisible checks (not active) are skipped in Low Power Mode.
        #expect(make(lowPower: true, .deepIdle, autoRefresh: false) == nil)
        #expect(make(lowPower: true, .backgroundUnfocused, autoRefresh: false) == nil)
        #expect(make(every: 1800, .deepIdle, autoRefresh: true) == BackgroundAlertSchedule(interval: 1800, tolerance: 450))
        #expect(make(.backgroundUnfocused, autoRefresh: true) != nil)
        // Active with auto-refresh on: the regular refresh already evaluates alerts.
        #expect(make(.active, autoRefresh: true) == nil)
        // Active without auto-refresh: Low Power Mode makes no difference.
        #expect(make(.active, autoRefresh: false)?.tolerance == 225)
        #expect(make(lowPower: true, .active, autoRefresh: false)?.tolerance == 225)
    }

    @Test("3-state activity: frontmost+visible is active, another app in front is unfocused, invisible is deep idle")
    func activityState() {
        #expect(ActivityPolicy.state(isIdle: false, isFrontmost: true) == .active)
        #expect(ActivityPolicy.state(isIdle: false, isFrontmost: false) == .backgroundUnfocused)
        #expect(ActivityPolicy.state(isIdle: true, isFrontmost: true) == .deepIdle)
        #expect(ActivityPolicy.state(isIdle: true, isFrontmost: false) == .deepIdle)
    }

    @Test("Low Power Mode never throttles foreground work, animations or media")
    func lowPowerNeverThrottlesActive() {
        for lowPower in [false, true] {
            #expect(ActivityPolicy.allowsBackgroundWork(.active, lowPowerMode: lowPower))
            #expect(!ActivityPolicy.allowsBackgroundWork(.backgroundUnfocused, lowPowerMode: lowPower))
            #expect(!ActivityPolicy.allowsBackgroundWork(.deepIdle, lowPowerMode: lowPower))
        }
        #expect(ActivityPolicy.allowsContinuousAnimation(.active))
        #expect(!ActivityPolicy.allowsContinuousAnimation(.backgroundUnfocused))
        #expect(!ActivityPolicy.allowsContinuousAnimation(.deepIdle))
        // A playing video survives losing focus, never deep idle.
        #expect(ActivityPolicy.allowsMediaPlayback(.active))
        #expect(ActivityPolicy.allowsMediaPlayback(.backgroundUnfocused))
        #expect(!ActivityPolicy.allowsMediaPlayback(.deepIdle))
        #expect(ActivityPolicy.allowsAlertCheck(.active, lowPowerMode: true))
        #expect(!ActivityPolicy.allowsAlertCheck(.deepIdle, lowPowerMode: true))
    }

    @Test("Maintenance: Low Power Mode holds back only invisible background passes")
    func maintenanceLowPower() {
        let now = Date(timeIntervalSince1970: 1_797_152_400)
        func run(_ trigger: CacheMaintenancePolicy.Trigger, lowPower: Bool) -> Bool {
            CacheMaintenancePolicy.shouldRun(trigger: trigger, interval: .daily, lastRun: now.addingTimeInterval(-48 * 3600),
                                             now: now, usageBytes: 50, capBytes: 100, lowPowerMode: lowPower)
        }
        #expect(run(.launch, lowPower: true))
        #expect(!run(.background, lowPower: true))
        #expect(run(.background, lowPower: false))
    }

    @Test("Image cache: flushed once 25 s after losing focus, at once in deep idle, never while active")
    func imageFlush() {
        #expect(ActivityPolicy.imageFlushDelay(.active) == nil)
        #expect(ActivityPolicy.imageFlushDelay(.backgroundUnfocused) == .seconds(25))
        #expect(ActivityPolicy.imageFlushDelay(.deepIdle) == .zero)
    }

    @Test("Catch-up refresh only on the way back to active, and only when the interval elapsed")
    func resumeCatchUp() {
        #expect(ActivityPolicy.isCatchUpTransition(from: .backgroundUnfocused, to: .active))
        #expect(ActivityPolicy.isCatchUpTransition(from: .deepIdle, to: .active))
        #expect(!ActivityPolicy.isCatchUpTransition(from: .active, to: .backgroundUnfocused))
        #expect(!ActivityPolicy.isCatchUpTransition(from: .backgroundUnfocused, to: .deepIdle))
        let now = Date(timeIntervalSince1970: 1_797_152_400)
        let policy = RefreshCatchUpPolicy(interval: 15 * 60)
        // Quick ⌘Tab (30 s): no network. Interval elapsed: one refresh. Cooldown blocks a second.
        #expect(!policy.isRefreshDue(lastRefreshAt: now.addingTimeInterval(-30), lastCatchUpAt: nil, now: now))
        #expect(policy.isRefreshDue(lastRefreshAt: now.addingTimeInterval(-16 * 60), lastCatchUpAt: nil, now: now))
        #expect(!policy.isRefreshDue(lastRefreshAt: now.addingTimeInterval(-16 * 60), lastCatchUpAt: now.addingTimeInterval(-10), now: now))
    }

    @Test("Enrichment: pausing for unfocused / deep idle stops the drain at once, resuming drains the queue and exits")
    func enrichmentPauseResume() async {
        let service = AuthorEnrichmentService(store: nil)
        await service.setPaused(true, epoch: 1)
        #expect(await service.isPaused)
        // A paused service returns immediately instead of spinning.
        await service.drain(onBatch: { _ in }, onDates: { _ in })
        await service.setPaused(false, epoch: 2)
        #expect(!(await service.isPaused))
        await service.drain(onBatch: { _ in }, onDates: { _ in })
        #expect(!(await service.hasPendingWork))
    }

    @Test("HTTP clients share one URLSession per timeout (connection pooling, no per-client sessions)")
    func sharedSessions() {
        let a = HTTPClient(timeout: 6), b = HTTPClient(timeout: 6), c = HTTPClient(timeout: 7.5)
        #expect(a.usesSharedSession(timeout: 6))
        #expect(b.usesSharedSession(timeout: 6))
        #expect(c.usesSharedSession(timeout: 7.5))
        #expect(!c.usesSharedSession(timeout: 6))
    }
}
