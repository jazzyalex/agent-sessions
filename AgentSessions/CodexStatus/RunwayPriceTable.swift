import Foundation
import CryptoKit

/// Which billing tier a usage record was served at.
///
/// Read from the record's own `usage.speed` and NEVER inferred from the model name:
/// Opus 4.7 rejects `speed: "fast"` outright, and Opus 4.6 accepts it and then bills
/// standard while still reporting `"standard"` — so a name-based guess would double
/// the bill in exactly the case that most looks like a fast session.
enum RunwaySpeedTier: String, Equatable, Sendable {
    case standard
    /// The provider did not expose a billing tier, but another trusted source
    /// normalized the record to the standard API-equivalent rate set. This is
    /// intentionally distinct from an observed `standard` value in provenance.
    case standardNormalized = "standard-normalized"
    case fast
    /// Sentinel used when a raw usage value is absent or not understood. It has
    /// no rate set: callers must not turn an unknown tier into standard pricing.
    case unknown

    /// The Claude source contract treats an absent speed as standard. An explicit
    /// value is evidence, so an unrecognized string or type must remain unknown
    /// and make pricing fail closed.
    init(usageValue: Any?) {
        guard let usageValue else { self = .standard; return }
        guard let raw = usageValue as? String,
              let tier = Self(rawValue: raw) else { self = .unknown; return }
        self = tier
    }
}

/// One coherent set of per-MTok rates.
///
/// Fast mode is a whole second rate set rather than a multiplier on the standard one.
/// Output is exactly 2× today, but that is a coincidence of the current price list,
/// and the cache multipliers are defined off the *fast* input base — a 1-hour write on
/// fast Opus 5 is 2 × $10, not 2 × $5.
struct RunwayRateSet: Equatable, Sendable {
    let inputPerMTok: Double        // fresh (non-cached) input
    let cachedInputPerMTok: Double  // cached-input reads
    let outputPerMTok: Double
    /// Short-retention cache write: Claude's 5-minute TTL (1.25× input), OpenAI's
    /// 30-minute retention. nil → falls back to input.
    let cacheWritePerMTok: Double?
    /// Long-retention cache write: Claude's 1-hour TTL (2× input), OpenAI's 12-hour
    /// retention. nil → falls back to the short-retention rate, then
    /// to input — the pre-split behavior, kept so a manifest published without this
    /// column still prices rather than dropping the session out of `$`.
    let cacheWrite1hPerMTok: Double?

    /// USD for a bundle of tokens at these rates.
    func dollars(input: Double,
                 cachedInput: Double,
                 output: Double,
                 cacheWrite5m: Double,
                 cacheWrite1h: Double) -> Double {
        let write5m = cacheWritePerMTok ?? inputPerMTok
        let write1h = cacheWrite1hPerMTok ?? write5m
        return (input * inputPerMTok
                + cachedInput * cachedInputPerMTok
                + output * outputPerMTok
                + cacheWrite5m * write5m
                + cacheWrite1h * write1h) / 1_000_000
    }
}

/// Per-model API price (USD per million tokens) for the runway `$` presentation:
/// the standard rate set, plus the fast-mode set for models that have one.
struct RunwayModelPrice: Equatable, Sendable {
    let standard: RunwayRateSet
    /// nil when this model has no fast tier. A record that nevertheless reports
    /// `speed: "fast"` is left UNPRICEABLE rather than billed at standard — silently
    /// halving a fast session is the exact failure this split exists to prevent, and
    /// the calculator already prefers an honest drop to a confident wrong number.
    let fast: RunwayRateSet?
    let longContext: RunwayLongContextPrice?
    /// Regional inference multiplier published for this exact model generation.
    /// nil means the model is not subject to regional pricing.
    let inferenceGeoUSMultiplier: Double?
    /// Dated rate changes, ascending by `from`. The row's own rates apply before the
    /// first one. Empty for a row whose price never changed, which is every row a
    /// manifest without `periods` produces.
    var periods: [RunwayPricePeriod] = []

    /// The price in force at `date`: the latest period that has started, else the
    /// row's own rates. A vendor price change then re-prices only usage after it.
    func effective(at date: Date) -> RunwayModelPrice {
        periods.last(where: { $0.from <= date })?.price ?? self
    }

    /// The price for usage known only to fall inside `interval` (a rollup with no
    /// per-request time). nil when the interval crosses a price change, because no
    /// single rate set is right for all of it.
    func effective(over interval: ClosedRange<Date>) -> RunwayModelPrice? {
        let first = periods.lastIndex(where: { $0.from <= interval.lowerBound })
        let last = periods.lastIndex(where: { $0.from <= interval.upperBound })
        guard first == last else { return nil }
        return effective(at: interval.lowerBound)
    }

    /// Rates for one observed tier, or nil when that tier has no rate set here.
    func rates(for speed: RunwaySpeedTier,
               contextInputTokens: Double? = nil,
               inferenceGeo: String? = nil) -> RunwayRateSet? {
        let base: RunwayRateSet?
        switch speed {
        case .standard, .standardNormalized: base = standard
        case .fast: base = fast
        case .unknown: base = nil
        }
        guard var resolved = base else { return nil }
        if let contextInputTokens, let longContext,
           contextInputTokens > longContext.thresholdInputTokens {
            resolved = RunwayRateSet(
                inputPerMTok: resolved.inputPerMTok * longContext.inputMultiplier,
                cachedInputPerMTok: resolved.cachedInputPerMTok * longContext.inputMultiplier,
                outputPerMTok: resolved.outputPerMTok * longContext.outputMultiplier,
                cacheWritePerMTok: resolved.cacheWritePerMTok.map { $0 * longContext.inputMultiplier },
                cacheWrite1hPerMTok: resolved.cacheWrite1hPerMTok.map { $0 * longContext.inputMultiplier }
            )
        }
        switch inferenceGeo {
        case nil, "global", "not_available", "": return resolved
        case "us":
            guard let multiplier = inferenceGeoUSMultiplier else { return nil }
            return resolved.scaled(by: multiplier)
        default: return nil
        }
    }

    /// Standard-rate accessors. Codex callers use these for an explicitly
    /// standard-normalized API-equivalent estimate because rollout logs do not
    /// preserve the actual service tier.
    var inputPerMTok: Double { standard.inputPerMTok }
    var cachedInputPerMTok: Double { standard.cachedInputPerMTok }
    var outputPerMTok: Double { standard.outputPerMTok }
    var cacheWritePerMTok: Double? { standard.cacheWritePerMTok }
    var cacheWrite1hPerMTok: Double? { standard.cacheWrite1hPerMTok }
}

/// One dated rate change for a model row. `price` carries no periods of its own.
struct RunwayPricePeriod: Equatable, Sendable {
    let from: Date
    let price: RunwayModelPrice
}

struct RunwayLongContextPrice: Equatable, Sendable {
    let thresholdInputTokens: Double
    let inputMultiplier: Double
    let outputMultiplier: Double
}

private extension RunwayRateSet {
    func scaled(by multiplier: Double) -> RunwayRateSet {
        RunwayRateSet(inputPerMTok: inputPerMTok * multiplier,
                      cachedInputPerMTok: cachedInputPerMTok * multiplier,
                      outputPerMTok: outputPerMTok * multiplier,
                      cacheWritePerMTok: cacheWritePerMTok.map { $0 * multiplier },
                      cacheWrite1hPerMTok: cacheWrite1hPerMTok.map { $0 * multiplier })
    }
}

/// Immutable view of one accepted price manifest. Session telemetry takes one
/// snapshot before pricing so a background refresh cannot mix revisions inside a
/// single session or between its event rows and total.
struct RunwayPriceSnapshot: Sendable {
    let models: [String: RunwayModelPrice]
    /// Normalized model string → `models` key. See `ModelPriceKeyResolver`.
    let aliases: [String: String]
    let updatedDate: String
    /// Changes only when the model/rate semantics change. Calibration scopes use
    /// this value so a date or note-only manifest edit does not discard learning.
    let revision: Int
    var semanticRevision: Int { revision }
    /// Exact canonical JSON fingerprint, including manifest metadata. Cache and
    /// telemetry provenance can use this when byte/content identity matters.
    let manifestFingerprint: String
    /// Provider name (`"claude"`, `"codex"`) → semantic hash of that provider's
    /// own rate rows. See `rateRevision(forProvider:)`.
    let providerRevisions: [String: Int]
    let antigravityQuota: AntigravityQuotaReferenceTable?
    let antigravityReferencePrices: [String: RunwayModelPrice]

    init(models: [String: RunwayModelPrice], aliases: [String: String] = [:],
         updatedDate: String, revision: Int, manifestFingerprint: String,
         providerRevisions: [String: Int] = [:], antigravityQuota: AntigravityQuotaReferenceTable? = nil,
         antigravityReferencePrices: [String: RunwayModelPrice] = [:]) {
        self.models = models
        self.aliases = aliases
        self.updatedDate = updatedDate
        self.revision = revision
        self.manifestFingerprint = manifestFingerprint
        self.providerRevisions = providerRevisions
        self.antigravityQuota = antigravityQuota
        self.antigravityReferencePrices = antigravityReferencePrices
    }

    /// Semantic hash of one provider's own rate rows. Weekly-quota calibration is
    /// keyed by this, never by the global `revision`.
    func rateRevision(forProvider provider: String) -> Int {
        providerRevisions[provider] ?? 0
    }

    func price(forModel slug: String?) -> RunwayModelPrice? {
        Self.price(forModel: slug, in: models)
    }

    /// Provider name → the `models` key prefixes that are that provider's OWN
    /// rows. The single definition behind both `rateRevision(forProvider:)` and
    /// `price(forModel:provider:)`.
    static let providerKeyPrefixes: [String: [String]] = [
        "claude": ["claude-"],
        "codex": ["gpt-", "codex-"]
    ]

    /// Lookup restricted to one provider's own rows. Runway burn and weekly-quota
    /// calibration measure the provider's quota spend; a Claude Code or Codex log
    /// routed to a third-party model (`glm-4.7`, a Kimi model) is not that spend,
    /// so it must stay unpriced there even though Session Info prices it. An
    /// unknown provider matches nothing.
    func price(forModel slug: String?, provider: String) -> RunwayModelPrice? {
        Self.price(forModel: slug, in: models, provider: provider)
    }

    static func price(forModel slug: String?,
                      in models: [String: RunwayModelPrice],
                      provider: String) -> RunwayModelPrice? {
        guard let prefixes = providerKeyPrefixes[provider] else { return nil }
        return price(forModel: slug, in: models, keyPrefixes: prefixes)
    }

    /// The single matcher. Claude keys keep their guarded prefix rule; every
    /// other key (GPT and all vendors) matches exactly or with a dated-snapshot
    /// suffix, never by bare prefix, so a variant such as `kimi-k2.7-code-v2`
    /// cannot inherit a base rate.
    static func price(forModel slug: String?,
                      in models: [String: RunwayModelPrice]) -> RunwayModelPrice? {
        price(forModel: slug, in: models, keyPrefixes: nil)
    }

    /// `keyPrefixes` nil considers every key; otherwise only keys with one of the
    /// prefixes may match.
    private static func price(forModel slug: String?,
                              in models: [String: RunwayModelPrice],
                              keyPrefixes: [String]?) -> RunwayModelPrice? {
        guard let slug, !slug.isEmpty else { return nil }
        func allowed(_ key: String) -> Bool {
            keyPrefixes.map { prefixes in prefixes.contains { key.hasPrefix($0) } } ?? true
        }
        if let exact = models[slug], allowed(slug) { return exact }
        var best: (key: String, price: RunwayModelPrice)?
        for (key, price) in models where slug.hasPrefix(key) && allowed(key) {
            if key.hasPrefix("claude-") {
                guard isRecognizedClaudeSlug(slug, extending: key) else { continue }
            } else {
                guard isDatedSnapshot(slug, extending: key) else { continue }
            }
            if best == nil || key.count > best!.key.count { best = (key, price) }
        }
        return best?.price
    }

    /// Raw slug first, so every session that prices today keeps its result; then
    /// the resolved key.
    func resolvedPrice(forModel raw: String?) -> (price: RunwayModelPrice, viaFreeRoute: Bool)? {
        if let direct = price(forModel: raw) { return (direct, false) }
        guard let resolved = ModelPriceKeyResolver.resolve(raw, aliases: aliases),
              let price = price(forModel: resolved.key) else { return nil }
        return (price, resolved.viaFreeRoute)
    }

    private static func isDatedSnapshot(_ slug: String, extending key: String) -> Bool {
        let suffix = String(slug.dropFirst(key.count))
        if suffix.count == 9, suffix.first == "-", suffix.dropFirst().allSatisfy(\.isNumber) { return true }
        guard suffix.count == 11, suffix.first == "-" else { return false }
        let date = Array(suffix.dropFirst())
        return date[4] == "-" && date[7] == "-"
            && date.enumerated().allSatisfy { index, character in
                index == 4 || index == 7 ? character == "-" : character.isNumber
            }
    }

    /// Generic Claude family key (`claude-<family>`) → the versions it may price.
    /// Bounded to versions whose rates have been verified. Numeric-looking future
    /// minors must not silently inherit an older family's price (for example
    /// Fable 5.2 from Fable 5.0).
    static let knownClaudeVersions: [String: Set<String>] = [
        "opus": ["4-5", "4-6", "4-7", "4-8", "5"],
        "sonnet": ["3", "3-5", "4", "4-5", "4-6", "5"],
        "haiku": ["4-5"],
        "fable": ["5"],
        "mythos": ["5"]
    ]

    fileprivate static func isRecognizedClaudeSlug(_ slug: String, extending key: String) -> Bool {
        let suffix = String(slug.dropFirst(key.count))
        guard !suffix.isEmpty, suffix.first == "-" else { return false }

        // Versioned keys accept the provider's dated alias form only. This keeps
        // `claude-sonnet-5-20260101` working without treating arbitrary suffixes
        // such as `claude-sonnet-5-preview` as the same priced model.
        let keyParts = key.split(separator: "-")
        let isGenericFamily = keyParts.count == 2
            && keyParts[0] == "claude"
            && knownClaudeVersions[String(keyParts[1])] != nil
        if !isGenericFamily {
            return Self.isClaudeDateSuffix(suffix)
        }

        var parts = suffix.dropFirst().split(separator: "-").map(String.init)
        if parts.last?.count == 8, parts.last?.allSatisfy(\.isNumber) == true {
            parts.removeLast()
        }
        let version = parts.joined(separator: "-")
        return knownClaudeVersions[String(keyParts[1])]?.contains(version) == true
    }

    private static func isClaudeDateSuffix(_ suffix: String) -> Bool {
        let digits = suffix.dropFirst()
        return digits.count == 8 && digits.allSatisfy(\.isNumber)
    }
}

/// Model→price lookup for `$` burn. Ships a compiled-in default snapshot and,
/// optionally, refreshes from a read-only public manifest so prices can be
/// corrected without an app release. The fetch is a plain GET of a static file —
/// no user or session data is sent (same trust model as the Sparkle appcast).
///
/// Lookup is **longest-prefix** for Claude and exact-or-dated-snapshot for every other key.
/// `revision` is a stable semantic hash of the model/rate content, so persisted
/// calibrations survive metadata-only edits. `manifestFingerprint` is the exact
/// canonical manifest identity exposed for verification; telemetry caches pair
/// `revision` with `updated` so metadata-only manifest changes also invalidate.
///
/// A cached or fetched manifest is only accepted when its `sequence` is strictly
/// greater than the loaded table's. Without that check, a client that cached an
/// older manifest would keep overriding a corrected bundled table forever
/// (indefinitely, if it's offline or the host still serves the old file).
///
/// `@unchecked Sendable`: lock-guarded mutable state touched from a background
/// URLSession callback (mirrors `RunwayAggregateBurnHold`).
final class RunwayPriceTable: @unchecked Sendable {
    static let shared = RunwayPriceTable()

    /// Only schema 2 is accepted. A schema-1 document — the legacy manifest that
    /// shipped clients still read — is rejected from every source, so it can never
    /// become the resolver source for a client that matches strictly.
    static let supportedVersion = 2
    static let legacyV1FileName = "prices.json"
    static let cacheFileName = "prices-v2.json"
    private static let manifestURL = URL(string: "https://jazzyalex.github.io/agent-sessions/prices-v2.json")!
    private static let refreshInterval: Duration = .seconds(15 * 60)
    private static let retryIntervals = [30, 60, 120, 240, 300]
    private static let manifestSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration)
    }()

    typealias ManifestRequest = @Sendable (
        URLRequest, @escaping @Sendable (Data?, HTTPURLResponse?) -> Void
    ) -> Void

    private let lock = NSLock()
    private let refreshEnabled: Bool
    private let refreshClock: @Sendable () -> ContinuousClock.Instant
    private let requestManifest: ManifestRequest
    private let persistManifest: @Sendable (Data) -> Void
    private let persistQuotaReference: @Sendable (Data) -> Void
    private var models: [String: RunwayModelPrice] = [:]
    private var aliases: [String: String] = [:]
    private var _revision = 0
    private var _manifestFingerprint = ""
    private var nextFetchAt: ContinuousClock.Instant?
    private var fetchInFlight = false
    private var consecutiveFailures = 0
    private var etag: String?
    /// `updated` of the table currently in `models`. Metadata only: it no longer
    /// orders manifests (`sequence` does), but telemetry stamps it onto results.
    private var loadedUpdated: String = ""
    /// `sequence` of the table currently loaded. Strictly increases on every edit.
    private var loadedSequence = 0
    private var providerRevisions: [String: Int] = [:]
    private var antigravityQuota: AntigravityQuotaReferenceTable?
    private var antigravityReferencePrices: [String: RunwayModelPrice] = [:]
    private var antigravityReferenceSequence = 0

    struct DecodedManifest {
        let models: [String: RunwayModelPrice]
        let aliases: [String: String]
        let updated: String
        let sequence: Int
        let semanticRevision: Int
        let providerRevisions: [String: Int]
        let manifestFingerprint: String
        let antigravityQuota: AntigravityQuotaReferenceTable?
    }

    init(loadBundled: Bool = true, readCache: Bool = true,
         refreshClock: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
         requestManifest: ManifestRequest? = nil,
         cacheDirectory: URL? = nil,
         persistManifest: (@Sendable (Data) -> Void)? = nil) {
        let usesProductionTransport = requestManifest == nil
        let usesProductionCache = cacheDirectory == nil
        self.refreshEnabled = !AppRuntime.isRunningTests || !usesProductionTransport
        self.refreshClock = refreshClock
        self.requestManifest = requestManifest ?? { request, completion in
            Self.manifestSession.dataTask(with: request) { data, response, error in
                completion(error == nil ? data : nil, response as? HTTPURLResponse)
            }.resume()
        }
        self.persistManifest = persistManifest ?? { data in
            guard !AppRuntime.isRunningTests || cacheDirectory != nil else { return }
            Self.persist(data, to: Self.cacheURL(in: cacheDirectory))
        }
        persistQuotaReference = { data in
            guard !AppRuntime.isRunningTests || cacheDirectory != nil else { return }
            Self.persist(data, to: Self.quotaReferenceCacheURL(in: cacheDirectory))
        }
        if loadBundled, let decoded = Self.decode(Data(Self.bundledJSON.utf8)) {
            install(decoded)
        }
        // Overlay a previously fetched manifest only when its sequence is higher.
        if readCache, (!AppRuntime.isRunningTests || !usesProductionCache),
           let data = try? Data(contentsOf: Self.cacheURL(in: cacheDirectory)),
           let decoded = Self.decode(data) {
            adopt(decoded)
        }
        if readCache, (!AppRuntime.isRunningTests || !usesProductionCache),
           let data = try? Data(contentsOf: Self.quotaReferenceCacheURL(in: cacheDirectory)),
           let decoded = Self.decode(data) {
            installQuotaReference(from: decoded)
        }
    }

    /// Called from `init` without the lock (no other thread can hold the instance
    /// yet) and from `adopt` under it.
    private func install(_ decoded: DecodedManifest) {
        models = decoded.models
        aliases = decoded.aliases
        loadedUpdated = decoded.updated
        loadedSequence = decoded.sequence
        _revision = decoded.semanticRevision
        providerRevisions = decoded.providerRevisions
        _manifestFingerprint = decoded.manifestFingerprint
        installQuotaReference(from: decoded)
    }

    /// Price-only manifest updates keep the last reference and its fallback
    /// price rows, which stay private to quota estimation.
    private func installQuotaReference(from decoded: DecodedManifest) {
        guard let reference = decoded.antigravityQuota, decoded.sequence > antigravityReferenceSequence else { return }
        antigravityQuota = reference
        let fallbackModels = reference.fallbackPriceModels
        antigravityReferencePrices = decoded.models.filter { fallbackModels.contains($0.key) }
        antigravityReferenceSequence = decoded.sequence
    }

    /// The single acceptance rule for every source: take a manifest only when its
    /// `sequence` is strictly greater than the loaded one. Equal sequence keeps the
    /// loaded table, so a corrected bundle is never shadowed by a cache written
    /// earlier the same day.
    static let didUpdateNotification = Notification.Name("RunwayPriceTableDidUpdate")

    @discardableResult
    private func adopt(_ decoded: DecodedManifest) -> Bool {
        lock.lock()
        guard decoded.sequence > loadedSequence else {
            lock.unlock()
            return false
        }
        install(decoded)
        lock.unlock()
        NotificationCenter.default.post(name: Self.didUpdateNotification, object: self)
        return true
    }

    var sequence: Int { lock.lock(); defer { lock.unlock() }; return loadedSequence }
    var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return models.isEmpty }
    var revision: Int { lock.lock(); defer { lock.unlock() }; return _revision }
    var semanticRevision: Int { revision }
    var manifestFingerprint: String { lock.lock(); defer { lock.unlock() }; return _manifestFingerprint }
    /// `updated` date of the table currently loaded. Stamped onto stored telemetry
    /// cost results so a saved figure can be re-judged when rates move.
    var updatedDate: String { lock.lock(); defer { lock.unlock() }; return loadedUpdated }

    func snapshot() -> RunwayPriceSnapshot {
        lock.lock(); defer { lock.unlock() }
        return RunwayPriceSnapshot(models: models, aliases: aliases, updatedDate: loadedUpdated,
                                   revision: _revision, manifestFingerprint: _manifestFingerprint,
                                   providerRevisions: providerRevisions, antigravityQuota: antigravityQuota,
                                   antigravityReferencePrices: antigravityReferencePrices)
    }

    func rateRevision(forProvider provider: String) -> Int {
        snapshot().rateRevision(forProvider: provider)
    }

    /// nil slug or no safe matching key → nil (→ $ unpriceable).
    func price(forModel slug: String?) -> RunwayModelPrice? {
        lock.lock(); defer { lock.unlock() }
        return RunwayPriceSnapshot.price(forModel: slug, in: models)
    }

    /// See `RunwayPriceSnapshot.price(forModel:provider:)`.
    func price(forModel slug: String?, provider: String) -> RunwayModelPrice? {
        lock.lock(); defer { lock.unlock() }
        return RunwayPriceSnapshot.price(forModel: slug, in: models, provider: provider)
    }

    /// Called by the existing priced-view refresh loops. One request is shared
    /// across views, including when they become visible again after sleep.
    func refreshInBackground() {
        guard refreshEnabled else { return }
        lock.lock()
        if fetchInFlight || nextFetchAt.map({ refreshClock() < $0 }) == true {
            lock.unlock(); return
        }
        fetchInFlight = true
        let sentETag = etag
        lock.unlock()
        var request = URLRequest(url: Self.manifestURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue(sentETag, forHTTPHeaderField: "If-None-Match")
        requestManifest(request) { [weak self] data, response in
            self?.finishRefresh(data: data, response: response, sentETag: sentETag)
        }
    }

    private func finishRefresh(data: Data?, response: HTTPURLResponse?, sentETag: String?) {
        let decoded = response?.statusCode == 200 ? data.flatMap(Self.decode) : nil
        if let decoded, let data, adopt(decoded) {
            persistManifest(data)
            if decoded.antigravityQuota != nil { persistQuotaReference(data) }
        }
        lock.lock(); defer { lock.unlock() }
        let delay: Duration
        if let decoded {
            etag = decoded.sequence >= loadedSequence ? response?.value(forHTTPHeaderField: "ETag") : nil
            consecutiveFailures = 0
            delay = Self.refreshInterval
        } else if response?.statusCode == 304, sentETag != nil {
            consecutiveFailures = 0
            delay = Self.refreshInterval
        } else {
            let intervals = Self.retryIntervals
            delay = .seconds(intervals[consecutiveFailures])
            consecutiveFailures = min(consecutiveFailures + 1, intervals.count - 1)
        }
        nextFetchAt = refreshClock().advanced(by: delay)
        fetchInFlight = false
    }

    /// Writes the v2 cache file only. Never touches `legacyV1FileName`.
    private static func persist(_ data: Data, to url: URL? = nil) {
        try? data.write(to: url ?? cacheURL(), options: .atomic)
    }

    // MARK: - Decoding

    private struct Manifest: Decodable {
        let version: Int
        let sequence: Int?
        let updated: String?
        let aliases: [String: String]?
        let models: [String: RawPrice]
        let antigravityQuota: AntigravityQuotaReferenceTable?
    }
    /// The five rate fields, shared by a model's standard rates and its nested
    /// `fast` object. Spelled out twice rather than made recursive because a struct
    /// cannot store an Optional of itself.
    private struct RawRates: Decodable {
        let inputPerMTok: Double
        let cachedInputPerMTok: Double
        let outputPerMTok: Double
        let cacheWritePerMTok: Double?
        let cacheWrite1hPerMTok: Double?

        var rateSet: RunwayRateSet {
            RunwayRateSet(inputPerMTok: inputPerMTok,
                          cachedInputPerMTok: cachedInputPerMTok,
                          outputPerMTok: outputPerMTok,
                          cacheWritePerMTok: cacheWritePerMTok,
                          cacheWrite1hPerMTok: cacheWrite1hPerMTok)
        }

        var isValid: Bool {
            RawPrice.isRate(inputPerMTok) && RawPrice.isRate(cachedInputPerMTok)
                && RawPrice.isRate(outputPerMTok)
                && (cacheWritePerMTok.map(RawPrice.isRate) ?? true)
                && (cacheWrite1hPerMTok.map(RawPrice.isRate) ?? true)
        }
    }
    private struct RawLongContext: Decodable {
        let thresholdInputTokens: Double
        let inputMultiplier: Double
        let outputMultiplier: Double

        var isValid: Bool {
            thresholdInputTokens.isFinite && thresholdInputTokens >= 0
                && RawPrice.isMultiplier(inputMultiplier) && RawPrice.isMultiplier(outputMultiplier)
        }

        var price: RunwayLongContextPrice {
            RunwayLongContextPrice(thresholdInputTokens: thresholdInputTokens,
                                   inputMultiplier: inputMultiplier,
                                   outputMultiplier: outputMultiplier)
        }
    }
    /// A dated rate change. Standard rates are required; `fast`, `longContext` and
    /// `inferenceGeoUSMultiplier` fall back to the row's own when absent.
    private struct RawPeriod: Decodable {
        let from: String
        let inputPerMTok: Double
        let cachedInputPerMTok: Double
        let outputPerMTok: Double
        let cacheWritePerMTok: Double?
        let cacheWrite1hPerMTok: Double?
        let fast: RawRates?
        let longContext: RawLongContext?
        let inferenceGeoUSMultiplier: Double?

        /// `from` is a UTC calendar day (`YYYY-MM-DD`): the new rates apply from its
        /// midnight UTC.
        var fromDate: Date? {
            let formatter = DateFormatter()
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = "yyyy-MM-dd"
            return formatter.date(from: from)
        }

        var isValid: Bool {
            fromDate != nil
                && RawPrice.isRate(inputPerMTok) && RawPrice.isRate(cachedInputPerMTok)
                && RawPrice.isRate(outputPerMTok)
                && (cacheWritePerMTok.map(RawPrice.isRate) ?? true)
                && (cacheWrite1hPerMTok.map(RawPrice.isRate) ?? true)
                && (fast?.isValid ?? true)
                && (longContext?.isValid ?? true)
                && (inferenceGeoUSMultiplier.map(RawPrice.isMultiplier) ?? true)
        }

        func price(inheriting base: RunwayModelPrice) -> RunwayModelPrice {
            RunwayModelPrice(standard: RunwayRateSet(inputPerMTok: inputPerMTok,
                                                     cachedInputPerMTok: cachedInputPerMTok,
                                                     outputPerMTok: outputPerMTok,
                                                     cacheWritePerMTok: cacheWritePerMTok,
                                                     cacheWrite1hPerMTok: cacheWrite1hPerMTok),
                             fast: fast?.rateSet ?? base.fast,
                             longContext: longContext?.price ?? base.longContext,
                             inferenceGeoUSMultiplier: inferenceGeoUSMultiplier ?? base.inferenceGeoUSMultiplier)
        }
    }
    /// `cacheWrite1hPerMTok`, `fast` and `periods` are optional, so this still
    /// decodes a row published before any existed; an older client simply ignores
    /// the new keys. That is why `periods` sits beside the row's own rates instead of
    /// replacing them: an older client keeps pricing at the row's own rates.
    private struct RawPrice: Decodable {
        let inputPerMTok: Double
        let cachedInputPerMTok: Double
        let outputPerMTok: Double
        let cacheWritePerMTok: Double?
        let cacheWrite1hPerMTok: Double?
        let fast: RawRates?
        let longContext: RawLongContext?
        let inferenceGeoUSMultiplier: Double?
        let periods: [RawPeriod]?

        var standardRateSet: RunwayRateSet {
            RunwayRateSet(inputPerMTok: inputPerMTok,
                          cachedInputPerMTok: cachedInputPerMTok,
                          outputPerMTok: outputPerMTok,
                          cacheWritePerMTok: cacheWritePerMTok,
                          cacheWrite1hPerMTok: cacheWrite1hPerMTok)
        }

        /// A fetched manifest is adopted automatically, so a row must hold prices
        /// that can exist: finite, non-negative rates; finite positive multipliers.
        var isValid: Bool {
            Self.isRate(inputPerMTok) && Self.isRate(cachedInputPerMTok) && Self.isRate(outputPerMTok)
                && (cacheWritePerMTok.map(Self.isRate) ?? true)
                && (cacheWrite1hPerMTok.map(Self.isRate) ?? true)
                && (fast?.isValid ?? true)
                && (longContext?.isValid ?? true)
                && (inferenceGeoUSMultiplier.map(Self.isMultiplier) ?? true)
                && periodsAreValid
        }

        /// Every period valid, and `from` strictly ascending so the lookup is unambiguous.
        private var periodsAreValid: Bool {
            guard let periods else { return true }
            guard periods.allSatisfy(\.isValid) else { return false }
            let dates = periods.compactMap(\.fromDate)
            return zip(dates, dates.dropFirst()).allSatisfy { $0 < $1 }
        }

        var modelPrice: RunwayModelPrice {
            var price = RunwayModelPrice(standard: standardRateSet,
                                         fast: fast?.rateSet,
                                         longContext: longContext?.price,
                                         inferenceGeoUSMultiplier: inferenceGeoUSMultiplier)
            let base = price
            price.periods = (periods ?? []).compactMap { period in
                period.fromDate.map { RunwayPricePeriod(from: $0, price: period.price(inheriting: base)) }
            }
            return price
        }

        static func isRate(_ value: Double) -> Bool { value.isFinite && value >= 0 }
        static func isMultiplier(_ value: Double) -> Bool { value.isFinite && value > 0 }
    }

    /// Returns the decoded manifest only for schema 2 with a positive `sequence`
    /// and valid numbers in every row; nil otherwise (malformed, schema 1,
    /// unrecognized `version`, no `sequence`, or a negative or non-finite rate or
    /// multiplier → caller keeps its current table).
    private static func decode(_ data: Data) -> DecodedManifest? {
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == supportedVersion,
              let sequence = manifest.sequence, sequence > 0,
              !manifest.models.isEmpty,
              manifest.models.values.allSatisfy(\.isValid) else { return nil }
        let models = manifest.models.mapValues(\.modelPrice)
        guard manifest.antigravityQuota?.isValid(in: models) ?? true else { return nil }
        // An alias whose target row is missing is dropped rather than failing the
        // whole manifest; keys are compared lowercased by the resolver.
        let aliases = (manifest.aliases ?? [:]).reduce(into: [String: String]()) { out, pair in
            if models[pair.value] != nil { out[pair.key.lowercased()] = pair.value }
        }
        guard var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exactCanonical = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return nil }
        let fingerprint = SHA256.hash(data: exactCanonical).map { String(format: "%02x", $0) }.joined()
        object.removeValue(forKey: "_note")
        object.removeValue(forKey: "updated")
        object.removeValue(forKey: "sequence")
        object.removeValue(forKey: "antigravityQuota")
        guard let semantic = stableHash(object) else { return nil }

        // Only the provider's own rows hash in, and only their rate-bearing fields,
        // projected from the DECODED price. Aliases, sequence, notes, other vendors'
        // rows, and any future non-rate annotation on a row are excluded, so none of
        // them can discard Claude or Codex weekly calibration.
        func rates(_ set: RunwayRateSet?) -> Any {
            guard let set else { return NSNull() }
            return ["input": set.inputPerMTok, "cachedInput": set.cachedInputPerMTok,
                    "output": set.outputPerMTok,
                    "cacheWrite": set.cacheWritePerMTok as Any? ?? NSNull(),
                    "cacheWrite1h": set.cacheWrite1hPerMTok as Any? ?? NSNull()] as [String: Any]
        }
        func project(_ price: RunwayModelPrice) -> [String: Any] {
            var projected: [String: Any] = [
                "standard": rates(price.standard),
                "fast": rates(price.fast),
                "longContext": price.longContext.map {
                    ["threshold": $0.thresholdInputTokens, "input": $0.inputMultiplier,
                     "output": $0.outputMultiplier] as [String: Any]
                } as Any? ?? NSNull(),
                "geoUS": price.inferenceGeoUSMultiplier as Any? ?? NSNull()
            ]
            // Added only when present, so a row without periods hashes exactly as
            // it did before periods existed and no calibration is discarded.
            if !price.periods.isEmpty {
                projected["periods"] = price.periods.map {
                    ["from": $0.from.timeIntervalSince1970, "price": project($0.price)] as [String: Any]
                }
            }
            return projected
        }
        func revision(_ prefixes: [String]) -> Int {
            var projection: [String: Any] = [:]
            for (key, price) in models where prefixes.contains(where: { key.hasPrefix($0) }) {
                projection[key] = project(price)
            }
            return stableHash(projection) ?? 0
        }
        let providerRevisions = RunwayPriceSnapshot.providerKeyPrefixes.mapValues(revision)
        return DecodedManifest(models: models, aliases: aliases, updated: manifest.updated ?? "",
                               sequence: sequence, semanticRevision: semantic,
                               providerRevisions: providerRevisions,
                               manifestFingerprint: fingerprint, antigravityQuota: manifest.antigravityQuota)
    }

    private static func stableHash(_ object: Any) -> Int? {
        guard let canonical = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        else { return nil }
        let digest = SHA256.hash(data: canonical)
        return Int(digest.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } & UInt64(Int.max))
    }

    private static func cacheURL(in directory: URL? = nil) -> URL {
        if let directory {
            return directory.appendingPathComponent(cacheFileName)
        }
        #if DEBUG
        if let override = cacheDirectoryOverride {
            return override.appendingPathComponent(cacheFileName)
        }
        #endif
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory,
                                                 in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("AgentSessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(cacheFileName)
    }

    private static func quotaReferenceCacheURL(in directory: URL?) -> URL {
        cacheURL(in: directory).deletingLastPathComponent().appendingPathComponent("antigravity-quota-reference-v2.json")
    }

    #if DEBUG
    /// Test seam: when set, `cacheURL()` resolves inside this directory instead of
    /// Application Support.
    static var cacheDirectoryOverride: URL?

    /// Test seam: the same write `refreshInBackground` performs after adopting.
    func persistForTesting(_ data: Data) {
        persistManifest(data)
    }

    /// Test seam: load a manifest from raw JSON (bypassing the network/cache).
    /// Returns true if accepted — applies the same version + `sequence` rules
    /// as the real cache/network paths, so tests exercise production acceptance.
    @discardableResult
    func loadForTesting(json: Data) -> Bool {
        guard let decoded = Self.decode(json) else { return false }
        return adopt(decoded)
    }
    static func makeForTesting() -> RunwayPriceTable { RunwayPriceTable(loadBundled: true, readCache: false) }
    static func makeEmptyForTesting() -> RunwayPriceTable { RunwayPriceTable(loadBundled: false, readCache: false) }
    var refreshEnabledForTesting: Bool { refreshEnabled }
    #endif

    /// Compiled-in default snapshot. Also published at `docs/prices-v2.json` for the
    /// refresh — the two MUST stay identical, because whichever has the higher
    /// `sequence` wins outright and a rate that reaches only one of them is silently
    /// reverted by the other. Claude, GPT and codex-auto-review rows must also stay
    /// identical in the legacy schema-1 `docs/prices.json`.
    /// Verified 2026-09-09 against the official pricing pages
    /// (platform.claude.com/docs/en/about-claude/pricing and
    /// developers.openai.com/api/docs/pricing). Keyed by tier so longest-prefix
    /// resolves every generation (`claude-sonnet` → claude-sonnet-5, `gpt-5.6-sol`
    /// exact, `gpt-5` → any other gpt-5.x). Correct via docs/prices-v2.json — no rebuild.
    ///
    /// `cachedInputPerMTok` = cache-hit read (0.1× input). `cacheWritePerMTok` =
    /// short-retention cache write (Claude 5-minute, 1.25× input; OpenAI 30-minute);
    /// `cacheWrite1hPerMTok` = long-retention cache write (Claude 1-hour, 2× input;
    /// OpenAI 12-hour). Codex logs writes with no tier, so they take the short rate.
    /// GPT cache-write columns are populated only where the provider
    /// publishes a write rate; a positive unpriced write otherwise fails closed.
    ///
    /// `fast` is Anthropic's fast mode, a research preview on Opus 5.5, 5, and 4.8.
    /// Opus 5.5 is $8/$40 per MTok with a 0.05× cache read; 5 and 4.8 are
    /// $10/$50 with a 0.1× read. Cache writes are 1.25×/2× the fast input rate. The
    /// generic `claude-opus` key deliberately has NO fast set, so an Opus 4.6/4.7
    /// record that somehow reported `speed:"fast"` drops out of `$` instead of being
    /// billed at double. Sonnet 5's $2/$10 price is permanent; the generic Sonnet key
    /// stays at $3/$15 for Sonnet 4.x.
    static let bundledJSON = """
    {
      "version": 2,
      "sequence": 2026123001,
      "updated": "2026-12-30",
      "antigravityQuota": {
        "basis": "Google AI Pro. Claude Sonnet 5.5 Low held-out check for the default and one Gemini 4 Neon Medium turn for the Gemini pool. Other models and plans use reference estimates.",
        "fallback": { "weeklyPointsPerDollar": 22.989924, "fiveHourPointsPerDollar": 45.980075, "fallbackPriceModel": "claude-sonnet-5-5" },
        "pools": { "gemini": { "weeklyPointsPerDollar": 0.833396, "fiveHourPointsPerDollar": 3.333348, "fallbackPriceModel": "gemini-4-neon" } }
      },
      "aliases": { "claude-sonnet-5-5-low": "claude-sonnet-5-5", "claude sonnet 5.5": "claude-sonnet-5-5", "claude sonnet 4.6": "claude-sonnet-4-6", "gemini 3.6 flash": "gemini-3.6-flash", "gemini 3.8 flash": "gemini-3.8-flash", "gemini-4-neon-medium": "gemini-4-neon", "gemini-4-neon-xhigh": "gemini-4-neon", "gemini-4-neon-low": "gemini-4-neon", "gemini-4-neon-high": "gemini-4-neon", "gemini-4-hydrogen-low": "gemini-4-hydrogen", "gemini-4-hydrogen-medium": "gemini-4-hydrogen", "gemini-3.8-flash-medium": "gemini-3.8-flash", "cline-free/deepseek-v4.1-flash": "opencode/deepseek-v4.1-flash", "deepseek-v4.1-flash-free": "opencode/deepseek-v4.1-flash", "opencode/deepseek-v4.1-flash-free": "opencode/deepseek-v4.1-flash" },
      "_note": "2026-12-30: Added Claude Opus and Sonnet 5.6 at Anthropic API rates. Opus 5.6 Fast uses the published Anthropic-managed Google Cloud API-equivalent rate. 2026-12-01: GPT-5.6 Sol, its default alias, and the codex-auto-review estimate use the OpenAI list rate outside the August 21 through November 30, 2026 promotional period. 2026-11-17: OpenAI and Anthropic list rates include GPT-6.2 and Fable/Mythos 5.2 Standard and Fast. OpenCode Console DeepSeek V4.1 Flash rates include the published discount beginning November 22, 2026, the first complete UTC day after its announcement. Direct DeepSeek peak and off-peak pricing remains unresolved. The Solar Mini 4 reference estimates follow the documented Solar Mini 4.5 alias promotion from December 3 through December 15, 2026 UTC. Gemini 4 Hydrogen and Neon effort labels use their Gemini Developer API rates. Nemotron 3.5 Super VL uses the published OpenRouter API-equivalent rate. USD per million tokens. Served read-only to Agent Sessions' Session Runway $ burn; no user data is sent. Verified 2026-10-11 UTC from platform.claude.com and developers.openai.com. Claude Opus 4 and 4.1 retain their historical $15/$75 rates; generic Claude family aliases accept only versions with the same rate. Opus 5.5 cache reads are $0.20/MTok and fast input/output are $8/$40. Sonnet 5.5 is $2/$10 input/output, $0.10 cache reads (0.05x input), and $2.50/$4 cache writes. Fable and Mythos 5.1 cache reads are $0.25/MTok. GPT-6.1 Sol pricing verified 2026-09-30 UTC at developers.openai.com/api/docs/models/gpt-6.1-sol: $2/$10 input/output, $0.10 cache reads, $2.50 cache writes, and 2x fast rates. GPT-6.1 Terra pricing verified 2026-10-27 UTC at developers.openai.com/api/docs/pricing: $1/$5 input/output, $0.05 cache reads, $1.25 30-minute and $2.50 12-hour cache writes, and 2x fast rates. Astra, GPT-6.1 Sol/Terra, GPT-6 Sol/Luna, GPT-5.6 Sol, GPT-5.5, and GPT-5.4 requests above 272K input tokens use 2x input and 1.5x output rates. GPT prefix fallback accepts dated snapshots only; Claude family fallbacks accept only verified versions. cachedInputPerMTok is cache read; cacheWritePerMTok is the short-retention cache write (Claude 5-minute, 1.25x input; OpenAI 30-minute) and cacheWrite1hPerMTok the long-retention one (Claude 1-hour, 2x input; OpenAI 12-hour). OpenAI 30-minute and 12-hour write rates verified 2026-10-27 UTC at developers.openai.com/api/docs/pricing. Codex logs cache writes with no retention tier, so they price at the 30-minute rate. A positive cache-write volume with no published GPT write rate is unavailable. The optional fast object supplies model-specific fast-mode rates. codex-auto-review is an unpublished internal label priced at the GPT-5.6 Sol default. Schema 2. Clients adopt a manifest only when sequence is strictly greater than the loaded one, so raise sequence (YYYYMMDDNN) on every edit, in BOTH docs/prices-v2.json and the bundled copy in RunwayPriceTable.swift. Claude, GPT and codex-auto-review rows must also stay identical in the legacy docs/prices.json. Vendor rows below are schema-2 only and never go into docs/prices.json. Google rates verified 2026-10-14 at ai.google.dev: Gemini 3.8 Flash and 3.6 Flash Standard rates apply through December 31, 2026; their periods entry carries the $1.50/$0.15/$7.50 Google publishes from January 1, 2027, so usage is priced at the rate in force when it happened. A periods entry starts at midnight UTC on its from date and keeps the row's fast, longContext and inferenceGeoUSMultiplier unless it sets its own; older clients ignore it and keep the row's own rates; context-caching storage is billed per hour, so no cache-write rate. Z.ai rates verified 2026-10-14 at docs.z.ai. MiniMax rates verified 2026-10-14 at platform.minimax.io; minimax-m3.1-flash ($0.15 input, $0.015 cached input, $0.60 output) verified 2026-10-21 there, with no published cache-write rate or long-context tier, and free routes (cline-free/minimax-m3.1-flash) price at this base-model row. Moonshot rates verified 2026-10-14 at platform.kimi.ai. xAI rates verified 2026-10-14 at docs.x.ai: grok-4.6 bills every token at 2x when the prompt reaches 200k tokens; thresholdInputTokens is exclusive, so it is 199999. Meta rates verified 2026-10-14 at dev.meta.ai: muse-spark-1.3 is the Standard-mode rate; Meta states no long-context premium. muse-spark-1.3-contributor is Meta's Contributor-mode model ($0.10 input, $0.002 cached input, $0.20 output), verified 2026-10-14 at dev.meta.ai/docs/pricing-rate-limits; free contributor routes (muse-spark-1.3-contributor-free, cline-free/muse-spark-1.3-contributor) are priced at this base-model row. Aliases map the display names Antigravity records (Claude Sonnet 4.6, Gemini 3.6 Flash, Gemini 3.8 Flash; effort suffix stripped, lowercased) to their rows; added 2026-10-14.",
      "models": {
        "opencode/deepseek-v4.1-flash": {"inputPerMTok": 0.3, "cachedInputPerMTok": 0.006, "outputPerMTok": 1.2, "cacheWritePerMTok": null, "periods": [{"from": "2026-11-22", "inputPerMTok": 0.12, "cachedInputPerMTok": 0.0024, "outputPerMTok": 0.48, "cacheWritePerMTok": null}]},
        "nemotron-3.5-super-vl": {"inputPerMTok": 0.06, "cachedInputPerMTok": 0.01, "outputPerMTok": 0.35, "cacheWritePerMTok": null},
        "gpt-4o-mini": { "inputPerMTok": 0.15, "cachedInputPerMTok": 0.075, "outputPerMTok": 0.60, "cacheWritePerMTok": null },
        "solar-mini4": { "inputPerMTok": 0.10, "cachedInputPerMTok": 0.01, "outputPerMTok": 0.40, "cacheWritePerMTok": null, "periods": [{"from": "2026-12-03", "inputPerMTok": 0.01, "cachedInputPerMTok": 0.001, "outputPerMTok": 0.04, "cacheWritePerMTok": null}, {"from": "2026-12-16", "inputPerMTok": 0.10, "cachedInputPerMTok": 0.01, "outputPerMTok": 0.40, "cacheWritePerMTok": null}] },
        "mai-code-2-flash": {"inputPerMTok": 0.05, "cachedInputPerMTok": 0.005, "outputPerMTok": 0.25, "cacheWritePerMTok": null, "periods": [{"from": "2027-05-17", "inputPerMTok": 0.1, "cachedInputPerMTok": 0.01, "outputPerMTok": 0.5, "cacheWritePerMTok": null}]},
        "mai-code-1.1-flash": { "inputPerMTok": 0.20, "cachedInputPerMTok": 0.02, "outputPerMTok": 1.20, "cacheWritePerMTok": null },
        "kimi-k3": { "inputPerMTok": 3.0, "cachedInputPerMTok": 0.30, "outputPerMTok": 15.0, "cacheWritePerMTok": 3.0, "cacheWrite1hPerMTok": 6.0 },
        "claude-opus-5-6": { "inputPerMTok": 4.0, "cachedInputPerMTok": 0.2, "outputPerMTok": 20.0, "cacheWritePerMTok": 5.0, "cacheWrite1hPerMTok": 8.0, "inferenceGeoUSMultiplier": 1.1,
                            "fast": { "inputPerMTok": 8.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 40.0, "cacheWritePerMTok": 10.0, "cacheWrite1hPerMTok": 16.0 } },
        "claude-opus-5-5": { "inputPerMTok": 4.0, "cachedInputPerMTok": 0.2, "outputPerMTok": 20.0, "cacheWritePerMTok": 5.0, "cacheWrite1hPerMTok": 8.0, "inferenceGeoUSMultiplier": 1.1,
                            "fast": { "inputPerMTok": 8.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 40.0, "cacheWritePerMTok": 10.0, "cacheWrite1hPerMTok": 16.0 } },
        "claude-opus-5":   { "inputPerMTok": 5.0,  "cachedInputPerMTok": 0.5,   "outputPerMTok": 25.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 10.0, "inferenceGeoUSMultiplier": 1.1,
                             "fast": { "inputPerMTok": 10.0, "cachedInputPerMTok": 1.0, "outputPerMTok": 50.0, "cacheWritePerMTok": 12.5, "cacheWrite1hPerMTok": 20.0 } },
        "claude-opus-4-8": { "inputPerMTok": 5.0,  "cachedInputPerMTok": 0.5,   "outputPerMTok": 25.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 10.0, "inferenceGeoUSMultiplier": 1.1,
                             "fast": { "inputPerMTok": 10.0, "cachedInputPerMTok": 1.0, "outputPerMTok": 50.0, "cacheWritePerMTok": 12.5, "cacheWrite1hPerMTok": 20.0 } },
        "claude-opus-4":   { "inputPerMTok": 15.0, "cachedInputPerMTok": 1.5,   "outputPerMTok": 75.0, "cacheWritePerMTok": 18.75, "cacheWrite1hPerMTok": 30.0 },
        "claude-opus-4-7": { "inputPerMTok": 5.0,  "cachedInputPerMTok": 0.5,   "outputPerMTok": 25.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 10.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-opus-4-6": { "inputPerMTok": 5.0,  "cachedInputPerMTok": 0.5,   "outputPerMTok": 25.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 10.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-opus":     { "inputPerMTok": 5.0,  "cachedInputPerMTok": 0.5,   "outputPerMTok": 25.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 10.0 },
        "claude-sonnet-5-6": { "inputPerMTok": 2.0, "cachedInputPerMTok": 0.1, "outputPerMTok": 10.0, "cacheWritePerMTok": 2.5, "cacheWrite1hPerMTok": 4.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-sonnet-5-5": { "inputPerMTok": 2.0, "cachedInputPerMTok": 0.1, "outputPerMTok": 10.0, "cacheWritePerMTok": 2.5, "cacheWrite1hPerMTok": 4.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-sonnet-5": { "inputPerMTok": 2.0,  "cachedInputPerMTok": 0.2,   "outputPerMTok": 10.0, "cacheWritePerMTok": 2.5,  "cacheWrite1hPerMTok": 4.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-sonnet-4-6": { "inputPerMTok": 3.0, "cachedInputPerMTok": 0.3, "outputPerMTok": 15.0, "cacheWritePerMTok": 3.75, "cacheWrite1hPerMTok": 6.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-sonnet":   { "inputPerMTok": 3.0,  "cachedInputPerMTok": 0.3,   "outputPerMTok": 15.0, "cacheWritePerMTok": 3.75, "cacheWrite1hPerMTok": 6.0 },
        "claude-haiku-5-5": { "inputPerMTok": 0.1, "cachedInputPerMTok": 0.01, "outputPerMTok": 0.5, "cacheWritePerMTok": 0.125, "cacheWrite1hPerMTok": 0.2, "inferenceGeoUSMultiplier": 1.1,
                         "longContext": { "thresholdInputTokens": 100000, "inputMultiplier": 5.0, "outputMultiplier": 5.0 } },
        "claude-haiku":    { "inputPerMTok": 1.0,  "cachedInputPerMTok": 0.1,   "outputPerMTok": 5.0,  "cacheWritePerMTok": 1.25, "cacheWrite1hPerMTok": 2.0 },
        "claude-fable-5-2": {"inputPerMTok": 8.0, "cachedInputPerMTok": 0.2, "outputPerMTok": 40.0, "cacheWritePerMTok": 10.0, "cacheWrite1hPerMTok": 16.0, "fast": {"inputPerMTok": 16.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 80.0, "cacheWritePerMTok": 20.0, "cacheWrite1hPerMTok": 32.0}, "inferenceGeoUSMultiplier": 1.1},
        "claude-fable-5-1": { "inputPerMTok": 10.0, "cachedInputPerMTok": 0.25,  "outputPerMTok": 50.0, "cacheWritePerMTok": 12.5, "cacheWrite1hPerMTok": 20.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-fable":    { "inputPerMTok": 10.0, "cachedInputPerMTok": 1.0,   "outputPerMTok": 50.0, "cacheWritePerMTok": 12.5, "cacheWrite1hPerMTok": 20.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-mythos-5-2": {"inputPerMTok": 8.0, "cachedInputPerMTok": 0.2, "outputPerMTok": 40.0, "cacheWritePerMTok": 10.0, "cacheWrite1hPerMTok": 16.0, "fast": {"inputPerMTok": 16.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 80.0, "cacheWritePerMTok": 20.0, "cacheWrite1hPerMTok": 32.0}, "inferenceGeoUSMultiplier": 1.1},
        "claude-mythos-5-1": { "inputPerMTok": 10.0, "cachedInputPerMTok": 0.25, "outputPerMTok": 50.0, "cacheWritePerMTok": 12.5, "cacheWrite1hPerMTok": 20.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-mythos":   { "inputPerMTok": 10.0, "cachedInputPerMTok": 1.0,   "outputPerMTok": 50.0, "cacheWritePerMTok": 12.5, "cacheWrite1hPerMTok": 20.0, "inferenceGeoUSMultiplier": 1.1 },
        "claude-opus-4-1":  { "inputPerMTok": 15.0, "cachedInputPerMTok": 1.5,  "outputPerMTok": 75.0, "cacheWritePerMTok": 18.75, "cacheWrite1hPerMTok": 30.0 },
        "claude-3-opus":    { "inputPerMTok": 15.0, "cachedInputPerMTok": 1.5,  "outputPerMTok": 75.0, "cacheWritePerMTok": 18.75, "cacheWrite1hPerMTok": 30.0 },
        "claude-3-5-sonnet":{ "inputPerMTok": 3.0,  "cachedInputPerMTok": 0.3,  "outputPerMTok": 15.0, "cacheWritePerMTok": 3.75, "cacheWrite1hPerMTok": 6.0 },
        "claude-3-5-haiku": { "inputPerMTok": 0.8,  "cachedInputPerMTok": 0.08, "outputPerMTok": 4.0,  "cacheWritePerMTok": 1.0,  "cacheWrite1hPerMTok": 1.6 },
        "gpt-6.3-astra": {"inputPerMTok": 8.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 40.0, "cacheWritePerMTok": 10.0, "cacheWrite1hPerMTok": 20.0, "fast": {"inputPerMTok": 16.0, "cachedInputPerMTok": 0.8, "outputPerMTok": 80.0, "cacheWritePerMTok": 20.0, "cacheWrite1hPerMTok": 40.0}, "longContext": {"thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5}},
        "gpt-6.2-astra": {"inputPerMTok": 8.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 40.0, "cacheWritePerMTok": 10.0, "cacheWrite1hPerMTok": 20.0, "fast": {"inputPerMTok": 16.0, "cachedInputPerMTok": 0.8, "outputPerMTok": 80.0, "cacheWritePerMTok": 20.0, "cacheWrite1hPerMTok": 40.0}, "longContext": {"thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5}},
        "gpt-6.2-sol": {"inputPerMTok": 2.0, "cachedInputPerMTok": 0.1, "outputPerMTok": 10.0, "cacheWritePerMTok": 2.5, "cacheWrite1hPerMTok": 5.0, "fast": {"inputPerMTok": 4.0, "cachedInputPerMTok": 0.2, "outputPerMTok": 20.0, "cacheWritePerMTok": 5.0, "cacheWrite1hPerMTok": 10.0}, "longContext": {"thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5}},
        "gpt-6-astra":     { "inputPerMTok": 10.0, "cachedInputPerMTok": 1.0,   "outputPerMTok": 50.0, "cacheWritePerMTok": 12.5, "cacheWrite1hPerMTok": 25.0,
                             "fast": { "inputPerMTok": 20.0, "cachedInputPerMTok": 2.0, "outputPerMTok": 100.0, "cacheWritePerMTok": 25.0, "cacheWrite1hPerMTok": 50.0 },
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-6.1-sol":     { "inputPerMTok": 2.0,  "cachedInputPerMTok": 0.1,   "outputPerMTok": 10.0, "cacheWritePerMTok": 2.5, "cacheWrite1hPerMTok": 5.0,
                             "fast": { "inputPerMTok": 4.0, "cachedInputPerMTok": 0.2, "outputPerMTok": 20.0, "cacheWritePerMTok": 5.0, "cacheWrite1hPerMTok": 10.0 },
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-6.1-terra":   { "inputPerMTok": 1.0,  "cachedInputPerMTok": 0.05,  "outputPerMTok": 5.0,  "cacheWritePerMTok": 1.25, "cacheWrite1hPerMTok": 2.5,
                             "fast": { "inputPerMTok": 2.0, "cachedInputPerMTok": 0.1, "outputPerMTok": 10.0, "cacheWritePerMTok": 2.5, "cacheWrite1hPerMTok": 5.0 },
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-6-sol":       { "inputPerMTok": 2.0,  "cachedInputPerMTok": 0.2,   "outputPerMTok": 10.0, "cacheWritePerMTok": 2.5, "cacheWrite1hPerMTok": 5.0,
                             "fast": { "inputPerMTok": 4.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 20.0, "cacheWritePerMTok": 5.0, "cacheWrite1hPerMTok": 10.0 },
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-6-luna":      { "inputPerMTok": 0.1,  "cachedInputPerMTok": 0.01,  "outputPerMTok": 0.5,  "cacheWritePerMTok": 0.125, "cacheWrite1hPerMTok": 0.25,
                             "fast": { "inputPerMTok": 0.2, "cachedInputPerMTok": 0.02, "outputPerMTok": 1.0, "cacheWritePerMTok": 0.25, "cacheWrite1hPerMTok": 0.5 },
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-5.6-sol":     { "inputPerMTok": 5.0, "cachedInputPerMTok": 0.5, "outputPerMTok": 30.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 12.5,
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 },
                             "periods": [
                               { "from": "2026-08-21", "inputPerMTok": 4.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 20.0, "cacheWritePerMTok": 5.0, "cacheWrite1hPerMTok": 10.0 },
                               { "from": "2026-12-01", "inputPerMTok": 5.0, "cachedInputPerMTok": 0.5, "outputPerMTok": 30.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 12.5 }
                             ] },
        "gpt-5.6-terra":   { "inputPerMTok": 2.0,  "cachedInputPerMTok": 0.2,   "outputPerMTok": 12.0, "cacheWritePerMTok": 2.5, "cacheWrite1hPerMTok": 5.0,
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-5.6-luna":    { "inputPerMTok": 0.2,  "cachedInputPerMTok": 0.02,  "outputPerMTok": 1.2,  "cacheWritePerMTok": 0.25, "cacheWrite1hPerMTok": 0.5,
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-5.6":         { "inputPerMTok": 5.0, "cachedInputPerMTok": 0.5, "outputPerMTok": 30.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 12.5,
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 },
                             "periods": [
                               { "from": "2026-08-21", "inputPerMTok": 4.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 20.0, "cacheWritePerMTok": 5.0, "cacheWrite1hPerMTok": 10.0 },
                               { "from": "2026-12-01", "inputPerMTok": 5.0, "cachedInputPerMTok": 0.5, "outputPerMTok": 30.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 12.5 }
                             ] },
        "gpt-5.5":         { "inputPerMTok": 5.0,  "cachedInputPerMTok": 0.5,   "outputPerMTok": 30.0, "cacheWritePerMTok": null,
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-5.4-mini":    { "inputPerMTok": 0.75, "cachedInputPerMTok": 0.075, "outputPerMTok": 4.5,  "cacheWritePerMTok": null },
        "gpt-5.4":         { "inputPerMTok": 2.5,  "cachedInputPerMTok": 0.25,  "outputPerMTok": 15.0, "cacheWritePerMTok": null,
                             "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 } },
        "gpt-5":           { "inputPerMTok": 1.25, "cachedInputPerMTok": 0.125, "outputPerMTok": 10.0, "cacheWritePerMTok": null },
        "codex-auto-review": { "inputPerMTok": 5.0, "cachedInputPerMTok": 0.5, "outputPerMTok": 30.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 12.5,
                               "longContext": { "thresholdInputTokens": 272000, "inputMultiplier": 2.0, "outputMultiplier": 1.5 },
                               "periods": [
                                 { "from": "2026-08-21", "inputPerMTok": 4.0, "cachedInputPerMTok": 0.4, "outputPerMTok": 20.0, "cacheWritePerMTok": 5.0, "cacheWrite1hPerMTok": 10.0 },
                                 { "from": "2026-12-01", "inputPerMTok": 5.0, "cachedInputPerMTok": 0.5, "outputPerMTok": 30.0, "cacheWritePerMTok": 6.25, "cacheWrite1hPerMTok": 12.5 }
                               ] },
        "gemini-4-hydrogen": { "inputPerMTok": 1.5, "cachedInputPerMTok": 0.075, "outputPerMTok": 7.5, "cacheWritePerMTok": null },
        "gemini-4-neon": { "inputPerMTok": 3.0, "cachedInputPerMTok": 0.15, "outputPerMTok": 15.0, "cacheWritePerMTok": null },
        "gemini-3.8-flash": { "inputPerMTok": 0.75, "cachedInputPerMTok": 0.075, "outputPerMTok": 3.75, "cacheWritePerMTok": null, "periods": [{ "from": "2027-01-01", "inputPerMTok": 1.5, "cachedInputPerMTok": 0.15, "outputPerMTok": 7.5, "cacheWritePerMTok": null }] },
        "gemini-3.6-flash": { "inputPerMTok": 0.75, "cachedInputPerMTok": 0.075, "outputPerMTok": 3.75, "cacheWritePerMTok": null, "periods": [{ "from": "2027-01-01", "inputPerMTok": 1.5, "cachedInputPerMTok": 0.15, "outputPerMTok": 7.5, "cacheWritePerMTok": null }] },
        "glm-5.3-flash":   { "inputPerMTok": 0.15, "cachedInputPerMTok": 0.03,  "outputPerMTok": 0.5,  "cacheWritePerMTok": null },
        "glm-4.7":         { "inputPerMTok": 0.6,  "cachedInputPerMTok": 0.11,  "outputPerMTok": 2.2,  "cacheWritePerMTok": null },
        "minimax-m3.1-flash": { "inputPerMTok": 0.15, "cachedInputPerMTok": 0.015, "outputPerMTok": 0.6, "cacheWritePerMTok": null },
        "minimax-m2.5":    { "inputPerMTok": 0.3,  "cachedInputPerMTok": 0.03,  "outputPerMTok": 1.2,  "cacheWritePerMTok": 0.375 },
        "minimax-m2.1":    { "inputPerMTok": 0.3,  "cachedInputPerMTok": 0.03,  "outputPerMTok": 1.2,  "cacheWritePerMTok": 0.375 },
        "kimi-k2.7-code":  { "inputPerMTok": 0.95, "cachedInputPerMTok": 0.19,  "outputPerMTok": 4.0,  "cacheWritePerMTok": null },
        "grok-4.6":        { "inputPerMTok": 2.0,  "cachedInputPerMTok": 0.5,   "outputPerMTok": 6.0,  "cacheWritePerMTok": null,
                             "longContext": { "thresholdInputTokens": 199999, "inputMultiplier": 2.0, "outputMultiplier": 2.0 } },
        "muse-spark-1.3":  { "inputPerMTok": 1.25, "cachedInputPerMTok": 0.15,  "outputPerMTok": 4.25, "cacheWritePerMTok": null },
        "muse-spark-1.3-contributor": { "inputPerMTok": 0.1, "cachedInputPerMTok": 0.002, "outputPerMTok": 0.2, "cacheWritePerMTok": null }
      }
    }
    """
}
