import Darwin
import Foundation
import SQLite3

// MARK: - Zero-Python Native Usage Scanner Shell (mmap + POSIX dir/stat + Read-Only SQLite + v3 Cache)

final class NativeUsageScanner: @unchecked Sendable {
    static let shared = NativeUsageScanner()
    static let scanCacheFileName = "scan-cache-v3.bin"
    static let pricingCacheFileName = "litellm_pricing.json"
    static let pricingBackoffFileName = "litellm_pricing.json.backoff"

    let homeDir: String

    init(homeDir: String = NSHomeDirectory()) {
        self.homeDir = homeDir
    }

    func scanRange(
        _ rangeSpec: String,
        dataDirs: [String]? = nil,
        cacheDir: String? = nil,
        projectFilter: String? = nil,
        includeSessions: Bool = false,
        useCache: Bool = true,
        offline: Bool = false,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        now: Date = Date(),
        timeZone: TimeZone? = nil
    ) -> NativeScanReport? {
        nil
    }

    func scanYearTime(
        year: Int,
        dataDirs: [String]? = nil,
        cacheDir: String? = nil,
        projectFilter: String? = nil,
        useCache: Bool = true,
        gapMinutes: Int = NativeScannerLogic.defaultGapMinutes,
        timeZone: TimeZone? = nil
    ) -> (year: Int, gapMinutes: Int, days: [String: Int])? {
        nil
    }

    /// CLI-compatible entry point for Golden Oracle parity testing & benchmark harness.
    func runCLIArguments(_ argv: [String], now: Date = Date()) -> Data? {
        nil
    }
}
