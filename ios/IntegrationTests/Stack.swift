// Test users on a local Supabase stack (`supabase start`). Setup uses the service_role key to create
// confirmed users, so it refuses any non-local URL. Everything after setup runs through the app's own
// Live services with ordinary user sessions, exactly as the app does.
@testable import AppServices
import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Supabase
import XCTest

enum Stack {
    static let url = ProcessInfo.processInfo.environment["SUPABASE_URL"].flatMap(URL.init(string:))
    static let anonKey = ProcessInfo.processInfo.environment["SUPABASE_ANON_KEY"] ?? ""
    static let serviceKey = ProcessInfo.processInfo.environment["SUPABASE_SERVICE_ROLE_KEY"] ?? ""

    static func requireLocal() throws -> URL {
        guard let url, !anonKey.isEmpty, !serviceKey.isEmpty else {
            throw XCTSkip("Set SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY (from `supabase status`)")
        }
        guard ["127.0.0.1", "localhost"].contains(url.host ?? "") else {
            throw XCTSkip("Refusing to create users on a non-local Supabase: \(url)")
        }
        return url
    }
}

/// One signed-in person with a verified TOTP factor (aal2), holding the app's Live services.
struct TestUser {
    let id: UUID
    let email: String
    let services: Services

    static func make(_ name: String) async throws -> TestUser {
        let url = try Stack.requireLocal()
        let email = "\(name)-\(UUID().uuidString.prefix(8).lowercased())@example.test"
        let password = "It-\(UUID().uuidString)"
        try await createConfirmedUser(url: url, email: email, password: password, displayName: name)

        let client = SupabaseClient(
            supabaseURL: url, supabaseKey: Stack.anonKey,
            options: SupabaseClientOptions(auth: .init(storage: MemoryStorage(), autoRefreshToken: false))
        )
        let services = Services(
            auth: LiveAuthService(client: client), family: LiveFamilyService(client: client),
            budget: LiveBudgetService(client: client), listings: LiveListingService(client: client),
            children: LiveChildService(client: client), goals: LiveGoalService(client: client),
            notes: LiveNoteService(client: client), loans: LiveLoanService(client: client),
            trips: LiveTripService(client: client), privacy: LivePrivacyService(client: client),
            sports: LiveSportService(client: client), tasks: LiveTaskService(client: client),
            vault: LiveVaultService(client: client), vaultIdentities: KeychainVaultIdentityStore()
        )
        try await services.auth.signIn(email: email, password: password)
        let state = try await services.auth.assurance()
        XCTAssertEqual(state, .enrollmentRequired)
        let enrollment = try await services.auth.enrollTOTP()
        try await services.auth.verifyTOTP(factorId: enrollment.factorId, code: totp(secret: enrollment.secret))
        let verified = try await services.auth.assurance()
        XCTAssertEqual(verified, .verified)
        let user = await services.auth.currentUser()
        return TestUser(id: try XCTUnwrap(user?.id), email: email, services: services)
    }

    private static func createConfirmedUser(url: URL, email: String, password: String, displayName: String) async throws {
        var request = URLRequest(url: url.appendingPathComponent("auth/v1/admin/users"))
        request.httpMethod = "POST"
        request.setValue(Stack.serviceKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(Stack.serviceKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "email": email, "password": password, "email_confirm": true,
            "user_metadata": ["display_name": displayName],
        ])
        let (body, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw NSError(domain: "admin/users", code: status, userInfo: [NSLocalizedDescriptionKey: String(decoding: body, as: UTF8.self)])
        }
    }
}

/// RFC 6238 code for "now" (30 s step, 6 digits, SHA-1), as an authenticator app computes it.
func totp(secret: String, at date: Date = Date()) -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    var bits = 0, value = 0, key = [UInt8]()
    for char in secret.uppercased() where char != "=" {
        guard let index = alphabet.firstIndex(of: char) else { continue }
        value = (value << 5) | index
        bits += 5
        if bits >= 8 { key.append(UInt8((value >> (bits - 8)) & 0xFF)); bits -= 8 }
    }
    let counter = UInt64(date.timeIntervalSince1970 / 30).bigEndian
    let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: withUnsafeBytes(of: counter) { Data($0) },
                                                           using: SymmetricKey(data: key)))
    let offset = Int(mac[19] & 0x0F)
    let code = (UInt32(mac[offset] & 0x7F) << 24 | UInt32(mac[offset + 1]) << 16
        | UInt32(mac[offset + 2]) << 8 | UInt32(mac[offset + 3])) % 1_000_000
    return String(format: "%06d", code)
}

final class MemoryStorage: AuthLocalStorage, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()
    func store(key: String, value: Data) throws { lock.withLock { values[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { values[key] } }
    func remove(key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}
