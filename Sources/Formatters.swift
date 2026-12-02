import Foundation

private enum DecimalNumberCache {
    static let lock = NSLock()
    static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f
    }()
}

func formatCost(_ value: Double) -> String {
    let v = value.isFinite ? value : 0
    if v >= 100 { return String(format: "$%.0f", v) }
    if v >= 10 { return String(format: "$%.1f", v) }
    return String(format: "$%.2f", v)
}

func formatCostTabular(_ value: Double) -> String {
    CurrencyFormatting.formatTabular(value)
}

func formatSignedPercent(_ value: Double) -> String {
    guard value.isFinite else { return "0%" }
    let rounded = Int(min(max(value, -999_999.0), 999_999.0).rounded())
    return rounded > 0 ? "+\(rounded)%" : "\(rounded)%"
}

func formatTokensShort(_ count: Int) -> String {
    if count >= 1_000_000_000 { return String(format: "%.1fb", Double(count) / 1_000_000_000) }
    if count >= 1_000_000 { return String(format: "%.1fm", Double(count) / 1_000_000) }
    if count >= 1_000 { return String(format: "%.1fk", Double(count) / 1_000) }
    return "\(count)"
}

func formatNumber(_ n: Int) -> String {
    DecimalNumberCache.lock.lock()
    defer { DecimalNumberCache.lock.unlock() }
    return DecimalNumberCache.formatter.string(from: NSNumber(value: n)) ?? "\(n)"
}

func timeAgo(_ date: Date, _ loc: Localizer) -> String {
    let elapsed = -date.timeIntervalSinceNow
    guard elapsed.isFinite else { return loc("justNow") }
    let seconds = Int(min(max(elapsed, 0.0), Double(Int.max / 2)))
    if seconds < 60 { return loc("justNow") }
    if seconds < 3600 { return String(format: loc("mAgo"), seconds / 60) }
    if seconds < 86400 { return String(format: loc("hAgo"), seconds / 3600) }
    return String(format: loc("dAgo"), seconds / 86400)
}
