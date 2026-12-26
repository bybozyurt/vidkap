import Foundation

/// Loosely typed access to a tool's JSON, where any field may be missing, null or change type.
struct JSONObject {
    private let raw: [String: Any]

    init?(_ data: Data) {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.raw = raw
    }

    private init(raw: [String: Any]) {
        self.raw = raw
    }

    func string(_ key: String) -> String? {
        raw[key] as? String
    }

    /// Numbers may arrive as text: ffprobe quotes all of its own.
    func double(_ key: String) -> Double? {
        let value = (raw[key] as? NSNumber)?.doubleValue ?? (raw[key] as? String).flatMap(Double.init)
        return value?.isFinite == true ? value : nil
    }

    func int(_ key: String) -> Int? {
        double(key).map { Int($0.rounded()) }
    }

    func bool(_ key: String) -> Bool {
        raw[key] as? Bool ?? false
    }

    func url(_ key: String) -> URL? {
        string(key).flatMap(URL.init(string:))
    }

    func object(_ key: String) -> JSONObject? {
        (raw[key] as? [String: Any]).map(JSONObject.init(raw:))
    }

    func objects(_ key: String) -> [JSONObject] {
        (raw[key] as? [Any])?.compactMap { ($0 as? [String: Any]).map(JSONObject.init(raw:)) } ?? []
    }
}
