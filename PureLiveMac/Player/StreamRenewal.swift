import Foundation

/// Live play URLs expire. Refresh a few seconds before that so the picture
/// keeps moving, and treat a silent socket as a stall instead of waiting out
/// a long timeout.
enum StreamRenewal {
    static let leadTime: TimeInterval = 8
    static let stallTimeout: TimeInterval = 6
    static let minimumRetryDelay: TimeInterval = 1
    static let maximumRetryDelay: TimeInterval = 4

    static func expiryDate(for url: URL, openedAt: Date = Date()) -> Date? {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var values: [String: [String]] = [:]
        for item in items {
            guard let value = item.value, !value.isEmpty else { continue }
            values[item.name, default: []].append(value)
        }

        if let raw = values["expires"]?.last, let seconds = TimeInterval(raw), seconds > 1_000_000_000 {
            return Date(timeIntervalSince1970: seconds)
        }

        let expireValues = values["expire"] ?? []
        if expireValues.contains("300"), !expireValues.contains("0") {
            return openedAt.addingTimeInterval(300)
        }
        return nil
    }

    static func retryDelay(attempt: Int) -> TimeInterval {
        let scaled = minimumRetryDelay * pow(2, Double(max(attempt - 1, 0)))
        return min(max(scaled, minimumRetryDelay), maximumRetryDelay)
    }
}
