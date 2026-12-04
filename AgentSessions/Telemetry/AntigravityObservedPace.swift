import Foundation
import Observation
import OSLog

struct AntigravityObservedPace: Equatable, Sendable {
    struct Rate: Equatable, Sendable {
        let tokensPerHour: Double
        let dollarsPerHour: Double?
        let estimatedQuota: AntigravityQuotaReferenceTable.Rate?
    }

    let byPool: [AntigravityQuotaReferenceTable.Pool: Rate]
    let quiet: Rate

    func rate(for pool: AntigravityQuotaReferenceTable.Pool) -> Rate? {
        if pool == .unclassified {
            return byPool[pool] ?? (byPool.isEmpty ? quiet : nil)
        }
        // Unclassified usage may belong to this pool, so even a nonzero subtotal
        // cannot be shown as the pool's complete rate.
        guard byPool[.unclassified] == nil else { return nil }
        return byPool[pool] ?? quiet
    }
}

struct AntigravityPaceWindow: Sendable {
    static let duration: Duration = .seconds(300)
    static let minimumCoverage: Duration = .seconds(60)
    static let maximumGap: Duration = .seconds(15)

    private struct Batch: Sendable {
        let instant: ContinuousClock.Instant
        let events: [TelemetryUsageEvent]
    }

    private var start: ContinuousClock.Instant?
    private var last: ContinuousClock.Instant?
    private var batches: [Batch] = []

    func isContinuous(at instant: ContinuousClock.Instant) -> Bool {
        guard let last else { return false }
        return instant >= last && last.duration(to: instant) <= Self.maximumGap
    }

    mutating func reset(at instant: ContinuousClock.Instant) {
        start = instant
        last = instant
        batches.removeAll()
    }

    mutating func append(_ events: [TelemetryUsageEvent], at observed: ContinuousClock.Instant,
                         prices: RunwayPriceSnapshot) -> AntigravityObservedPace? {
        guard let start, isContinuous(at: observed) else {
            reset(at: observed)
            return nil
        }
        self.last = observed
        batches.removeAll { $0.instant.duration(to: observed) >= Self.duration }
        if !events.isEmpty { batches.append(Batch(instant: observed, events: events)) }
        // Bound work and retained pricing inputs even for unusually dense logs.
        guard batches.reduce(0, { $0 + $1.events.count }) <= 1_024 else {
            reset(at: observed)
            return nil
        }
        let coverage = min(start.duration(to: observed), Self.duration)
        guard coverage >= Self.minimumCoverage else { return nil }

        let window = batches.flatMap(\.events)
        let components = coverage.components
        let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
        let periodsPerHour = 3600 / seconds
        let quota = prices.antigravityQuota?.rate(events: window, periodsPerHour: periodsPerHour,
                                                prices: prices, now: Date())
        let grouped = Dictionary(grouping: window) { AntigravityQuotaReferenceTable.Pool(model: $0.model) }
        var rates: [AntigravityQuotaReferenceTable.Pool: AntigravityObservedPace.Rate] = [:]
        for (pool, events) in grouped {
            let tokens = events.reduce(0.0) { $0 + Double($1.topLineTokens) }
            let priced = TelemetryCostCalculator.price(events: events, fallbackSlices: [], snapshot: prices,
                                                       recordsCacheWrites: false).estimate
            rates[pool] = .init(tokensPerHour: tokens * periodsPerHour,
                                dollarsPerHour: priced.apiEquivalentUSD.map { $0 * periodsPerHour },
                                estimatedQuota: events.allSatisfy { $0.model != nil } ? quota?.byPool[pool] : nil)
        }
        return AntigravityObservedPace(byPool: rates, quiet: .init(tokensPerHour: 0, dollarsPerHour: 0,
                                                                estimatedQuota: quota.map { _ in .zero }))
    }
}

/// A single sampler for the visible floating and Notch session rows. The choice
/// of lens affects formatting only, so switching it preserves observed history.
@MainActor @Observable
final class AntigravityPaceStore {
    static let shared = AntigravityPaceStore()
    private static let logger = Logger(subsystem: "com.triada.AgentSessions", category: "AntigravityPace")

    enum Value: Equatable, Sendable {
        case measuring
        case unavailable
        case measured(AntigravityObservedPace)
    }

    struct Sample: Sendable {
        private var cursor: AntigravityRecentUsageReader.Cursor?
        private var window = AntigravityPaceWindow()
        private var lastIncomplete: ContinuousClock.Instant?

        mutating func observe(_ identity: AntigravityTranscriptIdentity, root: String,
                              prices: RunwayPriceSnapshot) -> Value {
            let clock = ContinuousClock()
            let previous = window.isContinuous(at: clock.now) ? cursor : nil
            let observation = AntigravityRecentUsageReader().observe(identity, cliRoot: root,
                                                                     previous: previous, now: Date())
            return accept(observation, at: clock.now, prices: prices)
        }

        mutating func accept(_ observation: AntigravityRecentUsageReader.Observation,
                             at observed: ContinuousClock.Instant, prices: RunwayPriceSnapshot) -> Value {
            let value: Value
            switch observation {
            case .baseline(let next):
                cursor = next
                window.reset(at: observed)
                value = .measuring
            case .appended(let next, let events):
                cursor = next
                value = window.append(events, at: observed, prices: prices).map(Value.measured) ?? .measuring
            case .incomplete(let next):
                cursor = next
                window.reset(at: observed)
                lastIncomplete = observed
                return .unavailable
            case .unreadable:
                cursor = nil
                window = AntigravityPaceWindow()
                return .unavailable
            }
            // Recovery can collect new usage, but a bad record still makes the
            // current five-minute total incomplete until it falls out of the window.
            if let lastIncomplete, lastIncomplete.duration(to: observed) < AntigravityPaceWindow.duration {
                return .unavailable
            }
            lastIncomplete = nil
            return value
        }
    }

    private(set) var values: [AntigravityTranscriptIdentity: Value] = [:]
    @ObservationIgnored private var consumers: [UUID: Set<AntigravityTranscriptIdentity>] = [:]
    @ObservationIgnored private var samples: [AntigravityTranscriptIdentity: Sample] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var revision: UInt64 = 0

    private var identities: Set<AntigravityTranscriptIdentity> {
        Set(consumers.values.flatMap { $0 })
    }

    func setDemand(_ surface: UUID, _ demand: Set<AntigravityTranscriptIdentity>) {
        let previous = identities
        consumers[surface] = demand.isEmpty ? nil : demand
        let current = identities
        guard current != previous else { return }
        Self.logger.debug("Visible Antigravity transcripts: \(current.count)")
        revision &+= 1
        samples = samples.filter { current.contains($0.key) }
        values = values.filter { current.contains($0.key) }
        guard !current.isEmpty else {
            task?.cancel()
            task = nil
            return
        }
        guard task == nil, !AppRuntime.isRunningTests else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func poll() async {
        let requested = identities
        guard !requested.isEmpty else { return }
        let currentRevision = revision
        let previous = samples
        let prices = RunwayPriceTable.shared.snapshot()
        let root = AntigravitySessionDiscovery().cliSessionsRoot().path
        let result = await Task.detached(priority: .utility) {
            var updated: [AntigravityTranscriptIdentity: Sample] = [:]
            var values: [AntigravityTranscriptIdentity: Value] = [:]
            for identity in requested {
                var sample = previous[identity] ?? Sample()
                values[identity] = sample.observe(identity, root: root, prices: prices)
                updated[identity] = sample
            }
            return (updated, values)
        }.value
        guard !Task.isCancelled, revision == currentRevision else { return }
        samples = result.0
        if values != result.1 {
            values = result.1
            let measured = values.values.filter {
                if case .measured = $0 { return true }
                return false
            }.count
            Self.logger.debug("Antigravity pace samples: \(self.values.count), measured: \(measured)")
        }
    }
}
