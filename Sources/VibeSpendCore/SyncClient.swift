import Foundation
import Observation

// MARK: - Token storage

public protocol TokenStore {
    func load() -> String?
    func save(_ token: String)
}

/// Stores the sync token in a local file with owner-only permissions (0600).
/// Unlike the Keychain, this survives ad-hoc rebuilds of the app: the binary's
/// code signature changes on every build, and Keychain ACLs would ask for
/// access (or deny it) each time.
public final class FileTokenStore: TokenStore {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public func load() -> String? {
        guard let data = try? Data(contentsOf: fileURL),
              let token = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty
        else { return nil }
        return token
    }

    public func save(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(trimmed.utf8).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            // The next sync attempt reports the missing token to the user.
        }
    }
}

/// In-memory token store for tests and dev snapshots.
public final class InMemoryTokenStore: TokenStore {
    private var token: String?

    public init(token: String? = nil) {
        self.token = token
    }

    public func load() -> String? { token }

    public func save(_ token: String) {
        self.token = token.isEmpty ? nil : token
    }
}

// MARK: - Persisted sync state

public struct SyncState: Codable, Equatable, Sendable {
    public var serverURLString: String
    public var enabled: Bool
    public var rev: Int

    public init(
        serverURLString: String = SyncEngine.defaultServerURLString,
        enabled: Bool = false,
        rev: Int = 0
    ) {
        self.serverURLString = serverURLString
        self.enabled = enabled
        self.rev = rev
    }
}

// MARK: - Wire format (must match server/server.py and the PWA)

struct WireEntry: Codable, Equatable, Sendable {
    var id: UUID
    var kind: EntryKind
    var amountMinor: Int
    var categoryID: UUID?
    var note: String
    var date: Date
    var updatedAt: Date
    var deletedAt: Date?
}

struct WireMeta: Codable, Equatable, Sendable {
    var currencySymbol: String
    var categories: [Category]
    var incomeCategories: [Category]
    var budgets: [Budget]
    var updatedAt: Date

    init(currencySymbol: String, categories: [Category], incomeCategories: [Category], budgets: [Budget] = [], updatedAt: Date) {
        self.currencySymbol = currencySymbol
        self.categories = categories
        self.incomeCategories = incomeCategories
        self.budgets = budgets
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case currencySymbol, categories, incomeCategories, budgets, updatedAt
    }

    /// `budgets` is optional on the wire for compatibility with servers that
    /// predate budgets; a missing key means "no budgets".
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        currencySymbol = try container.decode(String.self, forKey: .currencySymbol)
        categories = try container.decode([Category].self, forKey: .categories)
        incomeCategories = try container.decode([Category].self, forKey: .incomeCategories)
        budgets = try container.decodeIfPresent([Budget].self, forKey: .budgets) ?? []
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }
}

struct SyncRequestBody: Codable, Sendable {
    var since: Int
    var entries: [WireEntry]
    /// Sent only when this device changed categories / sources / currency.
    var meta: WireMeta?
}

struct SyncResponseBody: Codable, Sendable {
    var rev: Int
    var entries: [WireEntry]
    var meta: WireMeta?
}

private struct ServerErrorBody: Codable {
    var error: String
}

// MARK: - Sync engine

/// Talks to the self-hosted VibeSpend sync server (usually reachable only
/// through a VPN tunnel; the address is configured by the user). Local-first:
/// the app works offline, dirty entries are pushed on the next successful
/// sync, remote changes are merged with last-write-wins per entry.
@MainActor
@Observable
public final class SyncEngine {
    /// No server is configured out of the box; the user sets their own address.
    public nonisolated static let defaultServerURLString = ""

    public enum Phase: Equatable, Sendable {
        case disabled
        case idle
        case syncing
        case synced(Date)
        case failed(String)
    }

    public private(set) var phase: Phase = .disabled
    public private(set) var lastSyncedAt: Date?
    public private(set) var serverURLString: String
    public private(set) var enabled: Bool
    public private(set) var rev: Int
    public private(set) var token: String

    private let store: ExpenseStore
    private let stateURL: URL
    private let tokenStore: TokenStore
    private let session: URLSession
    private let clock: () -> Date

    private var isSyncing = false
    private var needsAnotherSync = false
    private var pollTask: Task<Void, Never>?

    public init(
        store: ExpenseStore,
        stateURL: URL? = nil,
        tokenStore: TokenStore? = nil,
        session: URLSession? = nil,
        clock: @escaping () -> Date = Date.init
    ) {
        self.store = store
        self.stateURL = stateURL ?? store.fileURL.deletingLastPathComponent().appendingPathComponent("sync.json")
        self.tokenStore = tokenStore ?? FileTokenStore(
            fileURL: store.fileURL.deletingLastPathComponent().appendingPathComponent("token")
        )
        self.clock = clock

        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 5
            configuration.timeoutIntervalForResource = 10
            configuration.waitsForConnectivity = false
            self.session = URLSession(configuration: configuration)
        }

        let saved = Self.loadState(from: self.stateURL)
        self.serverURLString = saved?.serverURLString ?? Self.defaultServerURLString
        self.enabled = saved?.enabled ?? false
        self.rev = saved?.rev ?? 0
        self.token = self.tokenStore.load() ?? ""
        self.phase = self.enabled ? .idle : .disabled
    }

    // MARK: Configuration

    public func configure(serverURLString: String, token: String, enabled: Bool) {
        let trimmedURL = serverURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlChanged = trimmedURL != self.serverURLString

        if trimmedToken != self.token {
            self.token = trimmedToken
            tokenStore.save(trimmedToken)
        }
        self.serverURLString = trimmedURL
        self.enabled = enabled
        if urlChanged {
            // New server: start from scratch, everything local becomes pending.
            rev = 0
            let allIDs = store.data.expenses.map(\.id) + store.data.incomes.map(\.id)
            store.markAllDirty(allIDs)
        }
        persistState()
        if enabled {
            if !isSyncing { phase = .idle }
            requestSync()
        } else {
            phase = .disabled
        }
    }

    /// Starts the background polling loop (every `interval` while enabled).
    public func startAutoSync(interval: Duration = .seconds(15)) {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, self.enabled else { continue }
                await self.syncNow()
            }
        }
    }

    public func stopAutoSync() {
        pollTask?.cancel()
        pollTask = nil
    }

    /// Fire-and-forget sync request; coalesces concurrent calls.
    public func requestSync() {
        guard enabled else { return }
        if isSyncing {
            needsAnotherSync = true
            return
        }
        Task { await syncNow() }
    }

    // MARK: Sync

    public func syncNow() async {
        guard enabled else {
            phase = .disabled
            return
        }
        guard !token.isEmpty else {
            phase = .failed("Укажи токен синхронизации")
            return
        }
        guard !serverURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            phase = .failed("Укажи адрес сервера")
            return
        }
        guard let url = Self.normalizedServerURL(from: serverURLString) else {
            phase = .failed("Некорректный адрес сервера")
            return
        }
        if isSyncing {
            needsAnotherSync = true
            return
        }
        isSyncing = true
        phase = .syncing

        let pending = pendingEntries()
        let sentMeta = currentMeta()
        let body = SyncRequestBody(since: rev, entries: pending, meta: sentMeta)

        var request = URLRequest(url: url.appendingPathComponent("api/sync"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? Self.wireEncoder.encode(body)

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                phase = .failed("Некорректный ответ сервера")
                finishSync()
                return
            }
            switch http.statusCode {
            case 200...299:
                break
            case 401:
                phase = .failed("Неверный токен")
                finishSync()
                return
            default:
                let serverMessage = (try? JSONDecoder().decode(ServerErrorBody.self, from: data))?.error
                phase = .failed(serverMessage.map { "Ошибка сервера: \($0)" } ?? "Ошибка сервера (\(http.statusCode))")
                finishSync()
                return
            }

            let decoded = try Self.wireDecoder.decode(SyncResponseBody.self, from: data)
            apply(decoded, pushed: pending, sentMeta: sentMeta)
            let now = clock()
            lastSyncedAt = now
            phase = .synced(now)
        } catch let error as URLError {
            phase = .failed(Self.message(for: error))
        } catch {
            phase = .failed("Некорректный ответ сервера")
        }
        finishSync()
    }

    private func finishSync() {
        isSyncing = false
        if needsAnotherSync {
            needsAnotherSync = false
            Task { await syncNow() }
        }
    }

    private func pendingEntries() -> [WireEntry] {
        let dirty = Set(store.data.dirtyEntryIDs)
        var result: [WireEntry] = []
        for expense in store.data.expenses where dirty.contains(expense.id) {
            result.append(WireEntry(
                id: expense.id,
                kind: .expense,
                amountMinor: expense.amountMinor,
                categoryID: expense.categoryID,
                note: expense.note,
                date: expense.date,
                updatedAt: expense.updatedAt,
                deletedAt: expense.deletedAt
            ))
        }
        for income in store.data.incomes where dirty.contains(income.id) {
            result.append(WireEntry(
                id: income.id,
                kind: .income,
                amountMinor: income.amountMinor,
                categoryID: income.sourceID,
                note: income.note,
                date: income.date,
                updatedAt: income.updatedAt,
                deletedAt: income.deletedAt
            ))
        }
        return result
    }

    /// Local settings only when this device actually changed them; otherwise
    /// `nil` so the server copy is adopted instead of overwriting it.
    private func currentMeta() -> WireMeta? {
        guard store.data.metaDirty else { return nil }
        return WireMeta(
            currencySymbol: store.currencySymbol,
            categories: store.categories,
            incomeCategories: store.incomeCategories,
            budgets: store.data.budgets,
            updatedAt: store.data.metaUpdatedAt
        )
    }

    private func apply(_ response: SyncResponseBody, pushed: [WireEntry], sentMeta: WireMeta?) {
        let remote = response.entries.map { entry in
            RemoteEntry(
                id: entry.id,
                kind: entry.kind,
                amountMinor: entry.amountMinor,
                categoryID: entry.categoryID,
                note: entry.note,
                date: entry.date,
                updatedAt: entry.updatedAt,
                deletedAt: entry.deletedAt
            )
        }
        store.applyRemote(remote)

        if let meta = response.meta {
            // Older server meta is ignored by the store; equal or newer is adopted
            // (ties go to the server, so devices converge even on epoch-0 defaults).
            store.applyRemoteMeta(
                categories: meta.categories,
                incomeCategories: meta.incomeCategories,
                budgets: meta.budgets,
                currencySymbol: meta.currencySymbol,
                updatedAt: meta.updatedAt
            )
            // Our pushed meta is on the server (echoed back, possibly newer from
            // another device): nothing left to upload.
            if let sentMeta, meta.updatedAt >= sentMeta.updatedAt {
                store.markMetaSynced()
            }
        }

        store.markEntriesSynced(pushed.map { (id: $0.id, updatedAt: $0.updatedAt) })
        rev = max(rev, response.rev)
        persistState()
    }

    // MARK: Helpers

    static func normalizedServerURL(from string: String) -> URL? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil
        else { return nil }
        return url
    }

    static func message(for error: URLError) -> String {
        switch error.code {
        case .timedOut, .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet, .dnsLookupFailed, .cannotFindHost:
            return "Сервер недоступен — включи VPN?"
        default:
            return "Нет связи с сервером"
        }
    }

    static let wireEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    static let wireDecoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    private static func loadState(from url: URL) -> SyncState? {
        guard let raw = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SyncState.self, from: raw)
    }

    private func persistState() {
        let state = SyncState(serverURLString: serverURLString, enabled: enabled, rev: rev)
        do {
            let directory = stateURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(state).write(to: stateURL, options: .atomic)
        } catch {
            // Sync state is recoverable (it only holds rev + settings); ignore write errors.
        }
    }
}
