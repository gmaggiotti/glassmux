import Foundation

/// Token counts of one or more model responses, split the way they're
/// billed. `input` is only the uncached part of the prompt.
public struct TokenUsage: Equatable, Sendable, Codable {
    public var input = 0
    public var output = 0
    public var cacheWrite5m = 0
    public var cacheWrite1h = 0
    public var cacheRead = 0

    public init(input: Int = 0, output: Int = 0, cacheWrite5m: Int = 0, cacheWrite1h: Int = 0, cacheRead: Int = 0) {
        self.input = input
        self.output = output
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.cacheRead = cacheRead
    }

    public var cacheWrite: Int { cacheWrite5m + cacheWrite1h }
    /// Everything the model read: uncached input plus cache writes and reads.
    public var prompt: Int { input + cacheWrite + cacheRead }
    public var total: Int { prompt + output }
    public var isZero: Bool { total == 0 }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(
            input: a.input + b.input, output: a.output + b.output,
            cacheWrite5m: a.cacheWrite5m + b.cacheWrite5m, cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h,
            cacheRead: a.cacheRead + b.cacheRead)
    }

    public static func += (a: inout TokenUsage, b: TokenUsage) { a = a + b }

    /// Read an API `usage` object as Claude Code records it. Cache writes
    /// without a 5m/1h breakdown count as 5-minute writes.
    public init(apiUsage u: [String: Any]) {
        func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        input = int(u["input_tokens"])
        output = int(u["output_tokens"])
        cacheRead = int(u["cache_read_input_tokens"])
        let writes = int(u["cache_creation_input_tokens"])
        if let split = u["cache_creation"] as? [String: Any] {
            cacheWrite5m = int(split["ephemeral_5m_input_tokens"])
            cacheWrite1h = int(split["ephemeral_1h_input_tokens"])
            // Trust the total if the breakdown doesn't add up to it.
            if cacheWrite5m + cacheWrite1h != writes { cacheWrite5m = writes - cacheWrite1h }
        } else {
            cacheWrite5m = writes
        }
    }
}

/// List prices in USD per million tokens.
public struct ModelPrice: Equatable, Sendable, Codable {
    public var input: Double
    public var output: Double
    public var cacheRead: Double
    /// Defaults to 1.25× input.
    public var cacheWrite5m: Double?
    /// Defaults to 2× input.
    public var cacheWrite1h: Double?
    /// Above this many prompt tokens, every rate is multiplied by
    /// `longContextMultiplier` (Claude Haiku 5.5).
    public var longContextAbove: Int?
    public var longContextMultiplier: Double?

    public init(
        input: Double, output: Double, cacheRead: Double, cacheWrite5m: Double? = nil,
        cacheWrite1h: Double? = nil, longContextAbove: Int? = nil, longContextMultiplier: Double? = nil
    ) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite5m = cacheWrite5m
        self.cacheWrite1h = cacheWrite1h
        self.longContextAbove = longContextAbove
        self.longContextMultiplier = longContextMultiplier
    }
}

/// Estimates what model responses cost at Anthropic's list prices. This is
/// an estimate: subscription plans aren't billed per token, and partner
/// clouds price differently. Users can override or add models in
/// `~/.glassmux/pricing.json` (`{"model-id": {"input": 4, "output": 20, "cacheRead": 0.2}}`).
public struct Pricing: Equatable, Sendable {
    /// When the built-in table was taken from Anthropic's published prices.
    public static let builtInAsOf = "2026-11-03"
    /// Fast mode bills at twice the standard rates.
    public static let fastMultiplier = 2.0

    /// Keyed by model id; a transcript's model matches the longest key it
    /// starts with, so dated or suffixed ids still find their price.
    public var models: [String: ModelPrice]

    public init(models: [String: ModelPrice]) {
        self.models = models
    }

    public static let builtIn = Pricing(models: [
        "claude-fable-5-2": ModelPrice(input: 8, output: 40, cacheRead: 0.20, cacheWrite5m: 10, cacheWrite1h: 16),
        "claude-mythos-5-2": ModelPrice(input: 8, output: 40, cacheRead: 0.20, cacheWrite5m: 10, cacheWrite1h: 16),
        "claude-fable-5-1": ModelPrice(input: 10, output: 50, cacheRead: 0.25),
        "claude-mythos-5-1": ModelPrice(input: 10, output: 50, cacheRead: 0.25),
        "claude-fable-5": ModelPrice(input: 10, output: 50, cacheRead: 1.00),
        "claude-mythos-5": ModelPrice(input: 10, output: 50, cacheRead: 1.00),
        "claude-opus-5-5": ModelPrice(input: 4, output: 20, cacheRead: 0.20),
        "claude-opus-5": ModelPrice(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-8": ModelPrice(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-7": ModelPrice(input: 5, output: 25, cacheRead: 0.50),
        "claude-opus-4-6": ModelPrice(input: 5, output: 25, cacheRead: 0.50),
        "claude-sonnet-5-5": ModelPrice(input: 2, output: 10, cacheRead: 0.10),
        "claude-sonnet-5": ModelPrice(input: 2, output: 10, cacheRead: 0.20),
        "claude-sonnet-4-6": ModelPrice(input: 3, output: 15, cacheRead: 0.30),
        "claude-haiku-5-5": ModelPrice(
            input: 0.10, output: 0.50, cacheRead: 0.01,
            longContextAbove: 100_000, longContextMultiplier: 5),
        "claude-haiku-4-5": ModelPrice(input: 1, output: 5, cacheRead: 0.10),
    ])

    public func price(for model: String) -> ModelPrice? {
        // "claude-opus-5-5[1m]" → "claude-opus-5-5"
        let id = model.split(separator: "[").first.map(String.init) ?? model
        if let exact = models[id] { return exact }
        return models.keys
            .filter { id.hasPrefix($0 + "-") }
            .max(by: { $0.count < $1.count })
            .flatMap { models[$0] }
    }

    /// USD for one response, or nil when the model has no known price.
    public func cost(_ usage: TokenUsage, model: String, fast: Bool = false) -> Double? {
        guard let p = price(for: model) else { return nil }
        var multiplier = fast ? Self.fastMultiplier : 1
        if let above = p.longContextAbove, usage.prompt > above { multiplier *= p.longContextMultiplier ?? 1 }
        let dollars =
            Double(usage.input) * p.input
            + Double(usage.output) * p.output
            + Double(usage.cacheRead) * p.cacheRead
            + Double(usage.cacheWrite5m) * (p.cacheWrite5m ?? p.input * 1.25)
            + Double(usage.cacheWrite1h) * (p.cacheWrite1h ?? p.input * 2)
        return dollars * multiplier / 1_000_000
    }

    /// The built-in table with the user's overrides from `file` on top. A
    /// missing file is normal; a broken one is reported and ignored.
    public static func load(overrides file: URL) -> (Pricing, warning: String?) {
        guard let data = try? Data(contentsOf: file) else { return (.builtIn, nil) }
        do {
            let overrides = try JSONDecoder().decode([String: ModelPrice].self, from: data)
            return (Pricing(models: builtIn.models.merging(overrides) { $1 }), nil)
        } catch {
            return (.builtIn, "ignored \(file.path): \(error.localizedDescription)")
        }
    }
}
