import FamilyCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation

/// Fetches the ECB reference rate to prefill the form; the person can always type another rate.
/// Any failure (offline, unsupported currency, unexpected answer) just means "no suggestion".
enum ExchangeRateClient {
    static func referenceRate(from: CurrencyCode, to: CurrencyCode, on day: LocalDate) async -> ReferenceRate? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing") { return nil }   // UI tests stay offline
        #endif
        let today = LocalDate(Date())
        guard let url = ExchangeRates.url(from: from, to: to, on: day, today: today) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        // A past day's rate never changes; today's appears in the afternoon, so ask again instead of reusing a cache.
        request.cachePolicy = day < today ? .returnCacheDataElseLoad : .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return ExchangeRates.parse(data, to: to)
    }
}
