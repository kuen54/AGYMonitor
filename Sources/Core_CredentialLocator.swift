import Foundation

// MARK: - Pure Read-Only External Credential & Quota Decoders (AGYCore, Foundation-only)

public enum CredentialLocator {
    public static let baseService = "Claude Code-credentials"

    public static func candidateConfigDirs(envConfigDir: String?, home: String) -> [String] {
        var dirs: [String] = []
        if let env = CoreKit.nonEmpty(envConfigDir) {
            dirs.append((env as NSString).expandingTildeInPath)
        }
        dirs.append(AGYLocator.claudeRoot(home: home))
        return dirs.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    public static func candidateCredentialFiles(envConfigDir: String?, home: String) -> [String] {
        candidateConfigDirs(envConfigDir: envConfigDir, home: home)
            .map { ($0 as NSString).appendingPathComponent(".credentials.json") }
    }

    public static func suffixedService(configDir: String, sha256Hex: (String) -> String) -> String {
        let hash = sha256Hex(configDir.precomposedStringWithCanonicalMapping)
        return "\(baseService)-\(hash.prefix(8))"
    }

    public static func candidateServices(envConfigDir: String?, home: String, sha256Hex: (String) -> String) -> [String] {
        let dirs = candidateConfigDirs(envConfigDir: envConfigDir, home: home)
        var services: [String] = []
        if let env = CoreKit.nonEmpty(envConfigDir) {
            services.append(suffixedService(configDir: (env as NSString).expandingTildeInPath, sha256Hex: sha256Hex))
        }
        services.append(baseService)
        services += dirs.map { suffixedService(configDir: $0, sha256Hex: sha256Hex) }
        return services.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    public static func parseModDate(_ attributes: String) -> String? {
        for line in attributes.split(separator: "\n") where line.contains("\"mdat\"<timedate>=") {
            guard let r = line.range(of: #"\"[0-9]{14}Z"#, options: .regularExpression) else { return nil }
            return String(line[r].dropFirst())
        }
        return nil
    }

    public static func pickNewest(_ found: [(service: String, modDate: String?)]) -> String? {
        var best: (service: String, modDate: String)?
        for item in found {
            let date = item.modDate ?? ""
            if best == nil || date > best!.modDate { best = (item.service, date) }
        }
        return best?.service
    }
}

public enum KeychainCodec {
    public static func decodeSecurityValue(_ text: String) -> String? {
        let trimmed = CoreKit.trim(text)
        if trimmed.isEmpty { return nil }
        if let d = trimmed.data(using: .utf8), (try? JSONSerialization.jsonObject(with: d)) != nil {
            return trimmed
        }
        var hex = trimmed
        if hex.hasPrefix("0x") || hex.hasPrefix("0X") { hex = String(hex.dropFirst(2)) }
        guard hex.count % 2 == 0,
              hex.range(of: "^[0-9a-fA-F]+$", options: .regularExpression) != nil else {
            return trimmed
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let b = UInt8(hex[i..<j], radix: 16) else { return trimmed }
            bytes.append(b)
            i = j
        }
        return String(data: Data(bytes), encoding: .utf8)
    }
}
