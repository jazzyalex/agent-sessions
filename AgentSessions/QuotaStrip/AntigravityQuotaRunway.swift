import Foundation

/// Published coefficients convert API-equivalent token weights into reference
/// quota burn. Actual balances and reset times come from agy usage.
struct AntigravityQuotaReferenceTable: Decodable, Sendable {
    struct Reference: Decodable, Sendable {
        let weeklyPointsPerDollar: Double
        let fiveHourPointsPerDollar: Double
        let fallbackPriceModel: String

        func isValid(in prices: [String: RunwayModelPrice]) -> Bool {
            weeklyPointsPerDollar.isFinite && weeklyPointsPerDollar > 0
                && fiveHourPointsPerDollar.isFinite && fiveHourPointsPerDollar > 0
                && prices[fallbackPriceModel] != nil
        }
    }

    struct Rate: Equatable, Sendable {
        let weeklyPercentPerHour: Double
        let fiveHourMinutesPerHour: Double
        static let zero = Rate(weeklyPercentPerHour: 0, fiveHourMinutesPerHour: 0)
    }

    enum Pool: String, CaseIterable, Sendable {
        case gemini, claudeGPT, unclassified

        init(family: AntigravityQuotaSnapshot.ModelFamily?) {
            switch family {
            case .gemini: self = .gemini
            case .claudeGPT: self = .claudeGPT
            case nil: self = .unclassified
            }
        }

        init(model: String?) {
            self.init(family: model.flatMap(AntigravityQuotaSnapshot.ModelFamily.init(model:)))
        }
    }

    struct Breakdown: Equatable, Sendable {
        let byPool: [Pool: Rate]
    }

    let fallback: Reference
    let pools: [String: Reference]?
    let models: [String: Reference]?

    var fallbackPriceModels: Set<String> {
        var keys: Set<String> = [fallback.fallbackPriceModel]
        pools?.values.forEach { keys.insert($0.fallbackPriceModel) }
        models?.values.forEach { keys.insert($0.fallbackPriceModel) }
        return keys
    }

    func isValid(in prices: [String: RunwayModelPrice]) -> Bool {
        fallback.isValid(in: prices)
            && (pools?.allSatisfy { ["gemini", "claudeGPT"].contains($0.key) && $0.value.isValid(in: prices) } ?? true)
            && (models?.allSatisfy { $0.key == $0.key.lowercased() && !$0.key.isEmpty && $0.value.isValid(in: prices) } ?? true)
    }

    func rate(events: [TelemetryUsageEvent], periodsPerHour: Double,
              prices: RunwayPriceSnapshot, now: Date) -> Breakdown? {
        var byPool: [Pool: Rate] = [:]
        for event in events where event.ownership == .session && event.topLineTokens > 0 {
            let raw = event.model?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let key = modelKey(raw, prices: prices)
            let pool = Pool(model: raw)
            let reference = raw.flatMap { models?[$0] } ?? key.flatMap { models?[$0] }
                ?? pools?[pool.rawValue] ?? fallback
            guard let price = raw.flatMap({ prices.models[$0] }) ?? prices.resolvedPrice(forModel: key)?.price
                ?? prices.models[reference.fallbackPriceModel] ?? prices.antigravityReferencePrices[reference.fallbackPriceModel]
            else { return nil }
            let dated = price.effective(at: event.observedAt ?? now)
            let rate = dated.rates(for: RunwaySpeedTier(rawValue: event.speed) ?? .unknown,
                                   contextInputTokens: event.contextInputTokens.map(Double.init),
                                   inferenceGeo: event.inferenceGeo) ?? dated.standard
            // Antigravity's observed counters expose input, cache reads and output.
            // Missing cache-write details don't prevent a reference quota estimate.
            let dollars = rate.dollars(input: Double(event.freshInputTokens),
                                       cachedInput: Double(event.cacheReadTokens),
                                       output: Double(event.outputTokens),
                                       cacheWrite5m: Double(event.cacheWrite5mTokens),
                                       cacheWrite1h: Double(event.cacheWrite1hTokens))
            let previous = byPool[pool, default: .zero]
            let weekly = previous.weeklyPercentPerHour + dollars * reference.weeklyPointsPerDollar * periodsPerHour
            let fiveHour = previous.fiveHourMinutesPerHour + dollars * reference.fiveHourPointsPerDollar * periodsPerHour * 3
            guard weekly.isFinite, fiveHour.isFinite else { return nil }
            byPool[pool] = Rate(weeklyPercentPerHour: weekly, fiveHourMinutesPerHour: fiveHour)
        }
        return Breakdown(byPool: byPool)
    }

    /// Keep exact model rows ahead of the base model. Antigravity also records
    /// display names and effort suffixes on the same base model.
    private func modelKey(_ model: String?, prices: RunwayPriceSnapshot) -> String? {
        guard let normalized = ModelPriceKeyResolver.resolve(model, aliases: prices.aliases)?.key else { return nil }
        if prices.models[normalized] != nil || models?[normalized] != nil { return normalized }
        let slug = normalized.split(whereSeparator: \.isWhitespace).joined(separator: "-")
        let canonical = ModelPriceKeyResolver.resolve(slug, aliases: prices.aliases)?.key ?? slug
        if prices.models[canonical] != nil || models?[canonical] != nil { return canonical }
        if let last = canonical.split(separator: "-").last,
           ["minimal", "low", "medium", "high", "xhigh", "max", "thinking"]
                .contains(last.trimmingCharacters(in: CharacterSet(charactersIn: "()"))) {
            return String(canonical.dropLast(last.count + 1))
        }
        return canonical
    }
}
