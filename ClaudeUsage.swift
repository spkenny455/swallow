import Foundation
import CryptoKit
import CZstd

enum ClaudeUsage {
    static func date(_ raw: Any?) -> Date? {
        guard let text = raw as? String else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        return iso.date(from:text) ?? ISO8601DateFormatter().date(from:text)
    }

    // Desktop's account-scoped response includes reset times and separately
    // named model limits. Look up only exact usage URLs for the active org.
    static func read(base: URL) -> [UsageWindow] {
        func json(_ name: String) -> [String:Any]? {
            guard let data = try? PrivateInput.read(base.appendingPathComponent(name),limit:8 * 1024 * 1024) else { return nil }
            return try? JSONSerialization.jsonObject(with:data) as? [String:Any]
        }
        guard let org = json("config.json")?["lastActiveOrgUuid"] as? String, UUID(uuidString:org) != nil else { return [] }
        let suffixes = ["","?via=plan","?via=plan&pace=1","?pace=1&via=plan","?pace=1","?skip_spend=1","?cedar_ember=1&skip_spend=1","?source=limit_revalidate","?source=limit_probe","?starry_waterfall=code_usage_band&skip_spend=1"]
        var best: [UsageWindow] = []
        for suffix in suffixes {
            let key = Data("1/0/https://claude.ai/api/organizations/\(org)/usage\(suffix)".utf8)
            let hash = Insecure.SHA1.hash(data:key).prefix(8).reversed().map { String(format:"%02x",$0) }.joined()
            let url = base.appendingPathComponent("Cache/Cache_Data/\(hash)_0")
            guard let file = try? PrivateInput.openRegularFile(url) else { continue }
            defer { try? file.close() }
            guard let data = try? file.read(upToCount:2_000_000), data.count < 2_000_000,
                  let response = response(data,key:key) else { continue }
            let rows = decode(response.json, reported:response.reported)
            if rows.contains(where:{ $0.scope == nil }), let stamp = rows.first?.reported,
               stamp > (best.first?.reported ?? .distantPast) { best = rows }
        }
        let samples = json("plan-usage-history.json")?["samples"] as? [[String:Any]]
        if let latest = samples?.filter({ $0["org"] as? String == org }).max(by:{
               ($0["t"] as? Double ?? 0) < ($1["t"] as? Double ?? 0)
           }), let stamp = latest["t"] as? Double,
           let usage = latest["u"] as? [String:Any] {
            let reported = Date(timeIntervalSince1970:stamp/1000)
            if reported > (best.first?.reported ?? .distantPast) {
                let history: [UsageWindow] = [("fh","5h"),("sd","weekly")].compactMap { key,label in
                    guard let used = usage[key] as? Double, (0...100).contains(used) else { return nil }
                    return UsageWindow(period:label,remaining:Int((100-used).rounded()),reported:reported,
                                       resets:best.first(where:{ $0.period == label && $0.scope == nil && ($0.resets ?? .distantPast) > reported })?.resets,historical:true)
                }
                // History may contain only one window. Keep other known
                // account windows and the model breakdown with their original dates.
                if !history.isEmpty {
                    let updated = Set(history.map(\.period))
                    return history + best.filter { $0.scope != nil || !updated.contains($0.period) }
                }
            }
        }
        return best
    }

    static func decode(_ json:[String:Any], reported:Date) -> [UsageWindow] {
        var rows: [UsageWindow] = []
        for (key,label) in [("five_hour","5h"),("seven_day","weekly")] {
            guard let info = json[key] as? [String:Any], let used = info["utilization"] as? Double, (0...100).contains(used) else { continue }
            rows.append(UsageWindow(period:label,remaining:Int((100-used).rounded()),reported:reported,resets:date(info["resets_at"])))
        }
        for item in json["limits"] as? [[String:Any]] ?? [] {
            guard let scope = item["scope"] as? [String:Any], let model = scope["model"] as? [String:Any],
                  let name = model["display_name"] as? String, let used = item["percent"] as? Double, (0...100).contains(used) else { continue }
            rows.append(UsageWindow(period:item["group"] as? String ?? "Model limit",remaining:Int((100-used).rounded()),reported:reported,resets:date(item["resets_at"]),scope:name))
        }
        return rows
    }

    private static func response(_ data:Data,key:Data) -> (json:[String:Any],reported:Date)? {
        let start = 24 + key.count
        guard data.count > start + 24, data[24..<start].elementsEqual(key),
              data.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset:12,as:UInt32.self).littleEndian }) == key.count else { return nil }
        let tail = data.subdata(in:start..<data.count)
        let marker = Data([0xd8,0x41,0x0d,0x97,0x45,0x6f,0xfa,0xf4])
        guard let eof = tail.range(of:marker), eof.lowerBound > 0 else { return nil }
        let payload = tail.prefix(upTo:eof.lowerBound)
        let body: Data
        if payload.starts(with:[0x28,0xb5,0x2f,0xfd]) {
            var out = Data(count:256*1024)
            let length = out.count
            let count = out.withUnsafeMutableBytes { dst in
                payload.withUnsafeBytes { src in ZSTD_decompress(dst.baseAddress,length,src.baseAddress,src.count) }
            }
            guard ZSTD_isError(count) == 0 else { return nil }
            body = out.prefix(count)
        } else { body = Data(payload) }
        guard let json = try? JSONSerialization.jsonObject(with:body) as? [String:Any] else { return nil }
        let headers = String(decoding:tail[eof.upperBound...],as:UTF8.self).components(separatedBy:"\0")
        guard let raw = headers.first(where:{ $0.lowercased().hasPrefix("date:") }) else { return nil }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let stamp = fmt.date(from:String(raw.dropFirst(5)).trimmingCharacters(in:.whitespaces)) else { return nil }
        return (json,stamp)
    }
}
