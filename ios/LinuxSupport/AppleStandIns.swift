// Stand-ins for the Keychain-backed types (Security framework is Apple-only) so the service layer
// builds on Linux for integration tests. Never part of the app target.
import FamilyCore
import Foundation
import Supabase

struct DeviceOnlyKeychainStorage: AuthLocalStorage {
    func store(key: String, value: Data) throws {}
    func retrieve(key: String) throws -> Data? { nil }
    func remove(key: String) throws {}
}

struct KeychainVaultIdentityStore: VaultIdentityStoring {
    func load(userId: UUID) throws -> VaultIdentity? { nil }
    func save(_ identity: VaultIdentity, userId: UUID) throws {}
    func remove(userId: UUID) throws {}
}

#if !canImport(Darwin)
extension String {
    init(localized key: String) { self = key }
}
#endif
