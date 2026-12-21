import Combine
import Foundation
import Security

struct PlatformAccount: Codable, Equatable {
    var platform: LivePlatform
    var cookie: String
    var displayName: String
    var loggedInAt: Date

    var isLoggedIn: Bool {
        CookieSupport.looksLoggedIn(platform, cookie: cookie)
    }
}

protocol AccountPersisting: AnyObject {
    func load() -> [LivePlatform: PlatformAccount]
    func save(_ accounts: [LivePlatform: PlatformAccount])
}

final class MemoryAccountStorage: AccountPersisting {
    private var accounts: [LivePlatform: PlatformAccount] = [:]

    func load() -> [LivePlatform: PlatformAccount] { accounts }

    func save(_ accounts: [LivePlatform: PlatformAccount]) {
        self.accounts = accounts
    }
}

final class KeychainAccountStorage: AccountPersisting {
    private let service = "app.purelive.mac.accounts"
    private let account = "platform-sessions"

    func load() -> [LivePlatform: PlatformAccount] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return [:] }
        let decoded = (try? JSONDecoder().decode([PlatformAccount].self, from: data)) ?? []
        return Dictionary(uniqueKeysWithValues: decoded.map { ($0.platform, $0) })
    }

    func save(_ accounts: [LivePlatform: PlatformAccount]) {
        let payload = (try? JSONEncoder().encode(Array(accounts.values))) ?? Data()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
        guard !accounts.isEmpty else { return }
        var add = query
        add[kSecValueData as String] = payload
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

final class AccountStore: ObservableObject {
    static let shared = AccountStore()

    @Published private(set) var accounts: [LivePlatform: PlatformAccount] = [:]

    private let storage: AccountPersisting
    private let lock = NSLock()

    init(storage: AccountPersisting = KeychainAccountStorage()) {
        self.storage = storage
        self.accounts = storage.load()
    }

    func cookie(for platform: LivePlatform) -> String {
        lock.lock()
        defer { lock.unlock() }
        return accounts[platform]?.cookie ?? ""
    }

    func isLoggedIn(_ platform: LivePlatform) -> Bool {
        CookieSupport.looksLoggedIn(platform, cookie: cookie(for: platform))
    }

    func account(for platform: LivePlatform) -> PlatformAccount? {
        lock.lock()
        defer { lock.unlock() }
        return accounts[platform]
    }

    func save(platform: LivePlatform, cookie: String, displayName: String = "") {
        let trimmed = cookie.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CookieSupport.looksLoggedIn(platform, cookie: trimmed) else { return }
        let record = PlatformAccount(
            platform: platform,
            cookie: trimmed,
            displayName: CookieSupport.displayName(platform, cookie: trimmed, fallback: displayName),
            loggedInAt: Date()
        )
        lock.lock()
        accounts[platform] = record
        let snapshot = accounts
        lock.unlock()
        storage.save(snapshot)
        SiteRegistry.resetSessions()
        publish()
    }

    func logout(_ platform: LivePlatform) {
        lock.lock()
        accounts.removeValue(forKey: platform)
        let snapshot = accounts
        lock.unlock()
        storage.save(snapshot)
        SiteRegistry.resetSessions()
        publish()
    }

    func replaceForTesting(_ accounts: [LivePlatform: PlatformAccount]) {
        lock.lock()
        self.accounts = accounts
        lock.unlock()
        storage.save(accounts)
        SiteRegistry.resetSessions()
        publish()
    }

    private func publish() {
        if Thread.isMainThread {
            objectWillChange.send()
        } else {
            DispatchQueue.main.async { self.objectWillChange.send() }
        }
    }
}
