/// USD per million tokens, standard tier, read on `checked` from the vendors' pricing pages.
/// A model that is not listed has no cost; nothing is guessed from a similar name.
public enum InspectPrices {
    public static let checked = "2026-12-22"
    public static let sources = ["https://platform.claude.com/docs/en/about-claude/pricing",
                                 "https://developers.openai.com/api/docs/pricing"]

    struct Price {
        var input, output, write5m, write1h, read: Double
        /// Above this many input tokens other rates apply.
        var limit: Int?
    }

    private static func claude(_ i: Double, _ o: Double, _ w5: Double, _ w1: Double, _ r: Double) -> Price {
        Price(input: i, output: o, write5m: w5, write1h: w1, read: r)
    }
    /// OpenAI prompts above 272K input tokens have long-context rates that are not listed here.
    private static func openai(_ i: Double, _ cached: Double, _ write: Double?, _ o: Double) -> Price {
        Price(input: i, output: o, write5m: write ?? i, write1h: write ?? i, read: cached, limit: 272_000)
    }

    private static let table: [String: Price] = [
        "claude-fable-5-2": claude(8, 40, 10, 16, 0.20), "claude-mythos-5-2": claude(8, 40, 10, 16, 0.20),
        "claude-fable-5-1": claude(10, 50, 12.5, 20, 0.25), "claude-mythos-5-1": claude(10, 50, 12.5, 20, 0.25),
        "claude-fable-5": claude(10, 50, 12.5, 20, 1), "claude-mythos-5": claude(10, 50, 12.5, 20, 1),
        "claude-opus-5-6": claude(4, 20, 5, 8, 0.20), "claude-opus-5-5": claude(4, 20, 5, 8, 0.20),
        "claude-opus-5": claude(5, 25, 6.25, 10, 0.50), "claude-opus-4-8": claude(5, 25, 6.25, 10, 0.50),
        "claude-opus-4-7": claude(5, 25, 6.25, 10, 0.50), "claude-opus-4-6": claude(5, 25, 6.25, 10, 0.50),
        "claude-opus-4-5": claude(5, 25, 6.25, 10, 0.50), "claude-opus-4-1": claude(15, 75, 18.75, 30, 1.50),
        "claude-opus-4": claude(15, 75, 18.75, 30, 1.50),
        "claude-sonnet-5-6": claude(2, 10, 2.5, 4, 0.10), "claude-sonnet-5-5": claude(2, 10, 2.5, 4, 0.10),
        "claude-sonnet-5": claude(2, 10, 2.5, 4, 0.20), "claude-sonnet-4-6": claude(3, 15, 3.75, 6, 0.30),
        "claude-sonnet-4-5": claude(3, 15, 3.75, 6, 0.30), "claude-sonnet-4": claude(3, 15, 3.75, 6, 0.30),
        "claude-haiku-4-5": claude(1, 5, 1.25, 2, 0.10),
        "gpt-6.3-astra": openai(8, 0.4, 10, 40), "gpt-6.2-astra": openai(8, 0.4, 10, 40),
        "gpt-6-astra": openai(10, 1, 12.5, 50), "gpt-6.2-sol": openai(2, 0.1, 2.5, 10),
        "gpt-6.1-sol": openai(2, 0.1, 2.5, 10), "gpt-6-sol": openai(2, 0.2, 2.5, 10),
        "gpt-6.1-terra": openai(1, 0.05, 1.25, 5), "gpt-6-luna": openai(0.1, 0.01, 0.125, 0.5),
        "gpt-5.6-sol": openai(5, 0.5, 6.25, 30), "gpt-5.6-terra": openai(2, 0.2, 2.5, 12),
        "gpt-5.6-luna": openai(0.2, 0.02, 0.25, 1.2), "gpt-5.5": openai(5, 0.5, nil, 30),
        "gpt-5.4": openai(2.5, 0.25, nil, 15), "gpt-5.4-mini": openai(0.75, 0.075, nil, 4.5),
        "gpt-5.2": openai(1.75, 0.175, nil, 14),
    ]

    /// `provider/model`, a `-YYYYMMDD` snapshot date and a `[1m]` suffix are stripped.
    static func key(_ model: String) -> String {
        var m = Substring(model.lowercased())
        if let slash = m.lastIndex(of: "/") { m = m[m.index(after: slash)...] }
        if let bracket = m.firstIndex(of: "[") { m = m[..<bracket] }
        let parts = m.split(separator: "-")
        if let last = parts.last, last.count == 8, Int(last) != nil { return parts.dropLast().joined(separator: "-") }
        return String(m)
    }

    public static func cost(model: String, tokens t: InspectTokens) -> InspectCost? {
        let k = key(model)
        var price = table[k]
        // Haiku 5.5 is priced by prompt length.
        if k == "claude-haiku-5-5" {
            price = t.totalInput <= 100_000 ? claude(0.10, 0.50, 0.125, 0.20, 0.01) : claude(0.50, 2.50, 0.625, 1, 0.05)
        }
        guard let p = price, p.limit.map({ t.totalInput <= $0 }) ?? true else { return nil }
        let usd = Double(t.input) * p.input + Double(t.output) * p.output + Double(t.cacheRead) * p.read
            + Double(t.cacheWrite - t.cacheWrite1h) * p.write5m + Double(t.cacheWrite1h) * p.write1h
        return InspectCost(usd: usd / 1_000_000, source: .priceTable)
    }
}
