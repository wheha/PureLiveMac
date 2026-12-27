import Combine
import Foundation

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

final class FileAccountStorage: AccountPersisting {
    let fileURL: URL
    private let fileManager: FileManager

    init(fileURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = base
                .appendingPathComponent("PureLiveMac", isDirectory: true)
                .appendingPathComponent("accounts.json")
        }
    }

    func load() -> [LivePlatform: PlatformAccount] {
        guard let data = try? Data(contentsOf: fileURL) else { return [:] }
        let decoded = (try? JSONDecoder().decode([PlatformAccount].self, from: data)) ?? []
        return Dictionary(uniqueKeysWithValues: decoded.map { ($0.platform, $0) })
    }

    func save(_ accounts: [LivePlatform: PlatformAccount]) {
        if accounts.isEmpty {
            if fileManager.fileExists(atPath: fileURL.path) {
                try? fileManager.removeItem(at: fileURL)
            }
            return
        }

        let dir = fileURL.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

            let payload = try JSONEncoder().encode(Array(accounts.values))
            let tmpURL = dir.appendingPathComponent(".accounts.\(UUID().uuidString).tmp")
            let created = fileManager.createFile(
                atPath: tmpURL.path,
                contents: payload,
                attributes: [.posixPermissions: 0o600]
            )
            guard created else { return }

            var targetURL = fileURL
            if fileManager.fileExists(atPath: fileURL.path) {
                if let replaced = try fileManager.replaceItemAt(fileURL, withItemAt: tmpURL) {
                    targetURL = replaced
                }
            } else {
                try fileManager.moveItem(at: tmpURL, to: fileURL)
            }

            try? fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
            var resolvedURL = targetURL.resolvingSymlinksInPath()
            resolvedURL.removeAllCachedResourceValues()
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? resolvedURL.setResourceValues(values)
        } catch {
            if let contents = try? fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for url in contents where url.lastPathComponent.hasPrefix(".accounts.") && url.pathExtension == "tmp" {
                    try? fileManager.removeItem(at: url)
                }
            }
        }
    }
}

final class AccountStore: ObservableObject {
    static let shared = AccountStore()

    @Published private(set) var accounts: [LivePlatform: PlatformAccount] = [:]

    private let storage: AccountPersisting
    private let lock = NSLock()

    init(storage: AccountPersisting = FileAccountStorage()) {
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
