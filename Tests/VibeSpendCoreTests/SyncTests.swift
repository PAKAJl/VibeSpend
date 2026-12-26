import Foundation
import Testing
@testable import VibeSpendCore

// MARK: - URLProtocol mock

final class MockURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (Int, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

extension URLRequest {
    /// URLSession moves `httpBody` into `httpBodyStream` before URLProtocol sees it.
    var capturedBody: Data? {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 16 * 1024
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: bufferSize)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) { self.value = value }

    func withLock<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private func makeEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .secondsSince1970
    return encoder
}

private func makeDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    return decoder
}

// MARK: - Token store

@Suite("FileTokenStore")
struct FileTokenStoreTests {
    @Test("Saves the token with owner-only permissions, loads it back and removes it when empty")
    func fileTokenStore() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeSpendTokenTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("token")
        let store = FileTokenStore(fileURL: url)

        #expect(store.load() == nil)
        store.save("  secret-token-123  ")
        #expect(store.load() == "secret-token-123")

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let permissions = try #require(attributes[.posixPermissions] as? Int)
        #expect(permissions == 0o600)

        store.save("")
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }
}

// MARK: - Sync tests

@MainActor
@Suite("SyncEngine", .serialized)
struct SyncTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    // Documentation address (RFC 5737 TEST-NET-1); requests are intercepted by MockURLProtocol.
    private static let urlString = "http://192.0.2.10:8787"

    private static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private static func makeFixture() -> (store: ExpenseStore, engine: SyncEngine, tokenStore: InMemoryTokenStore, stateURL: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeSpendSyncTests-\(UUID().uuidString)", isDirectory: true)
        let store = ExpenseStore(
            fileURL: dir.appendingPathComponent("store.json"),
            calendar: utcCalendar(),
            clock: { now }
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let tokenStore = InMemoryTokenStore()
        let stateURL = dir.appendingPathComponent("sync.json")
        let engine = SyncEngine(
            store: store,
            stateURL: stateURL,
            tokenStore: tokenStore,
            session: session,
            clock: { now }
        )
        return (store, engine, tokenStore, stateURL)
    }

    private static func waitUntil(
        timeout: TimeInterval = 3,
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(15))
        }
        return condition()
    }

    private static func isSynced(_ engine: SyncEngine) -> Bool {
        if case .synced = engine.phase { return true }
        return false
    }

    @Test("Pushes dirty entries and merges the server delta")
    func pushAndPull() async throws {
        let (store, engine, tokenStore, stateURL) = Self.makeFixture()
        let encoder = makeEncoder()
        let decoder = makeDecoder()

        let requests = Locked<[SyncRequestBody]>([])
        let responses = Locked<[(Int, Data)]>([])
        MockURLProtocol.handler = { request in
            let body = try decoder.decode(SyncRequestBody.self, from: request.capturedBody ?? Data())
            requests.withLock { $0.append(body) }
            let response: (Int, Data)? = responses.withLock { queue in
                queue.isEmpty ? nil : queue.removeFirst()
            }
            guard let response else { throw URLError(.badServerResponse) }
            return response
        }

        // First response: everything accepted, rev 7.
        let firstResponse = SyncResponseBody(rev: 7, entries: [], meta: nil)
        responses.withLock { $0.append((200, try! encoder.encode(firstResponse))) }

        store.add(amountMinor: 45_000, categoryID: store.categories.first?.id, note: "Обед", at: Self.now)
        let localID = try #require(store.expenses.first?.id)
        store.addCategory(name: "Кафе", emoji: "☕️")
        engine.configure(serverURLString: Self.urlString, token: "secret-token", enabled: true)

        #expect(await Self.waitUntil { Self.isSynced(engine) })
        #expect(engine.rev == 7)
        #expect(store.data.dirtyEntryIDs.isEmpty)
        #expect(engine.phase == .synced(Self.now))
        #expect(tokenStore.load() == "secret-token")
        #expect(FileManager.default.fileExists(atPath: stateURL.path))

        // The request carried the dirty entry plus full meta and auth.
        let firstRequest = try #require(requests.withLock { $0.first })
        #expect(firstRequest.since == 0)
        #expect(firstRequest.entries.count == 1)
        #expect(firstRequest.entries.first?.id == localID)
        #expect(firstRequest.entries.first?.kind == .expense)
        #expect(firstRequest.entries.first?.amountMinor == 45_000)
        #expect(firstRequest.entries.first?.categoryID == store.categories.first?.id)
        #expect(firstRequest.entries.first?.note == "Обед")
        let sentMeta = try #require(firstRequest.meta)
        #expect(sentMeta.currencySymbol == "₽")
        #expect(sentMeta.categories.count == 7)
        #expect(sentMeta.incomeCategories.count == 4)
        #expect(engine.token == "secret-token")

        // Second sync: server answers with a remote income, a tombstone for our
        // local expense and newer meta (currency "$", one category).
        store.add(amountMinor: 7_500, categoryID: store.categories.first?.id, note: "Метро", at: Self.now)
        let remoteIncomeID = UUID()
        let remoteExpenseID = UUID()
        let remoteCategory = Category(name: "Кафе", emoji: "☕️")
        let remoteMeta = WireMeta(
            currencySymbol: "$",
            categories: [remoteCategory],
            incomeCategories: [Category(name: "Зарплата", emoji: "💼")],
            updatedAt: Self.now.addingTimeInterval(60)
        )
        let secondResponse = SyncResponseBody(
            rev: 9,
            entries: [
                WireEntry(id: remoteIncomeID, kind: .income, amountMinor: 500_000, categoryID: nil, note: "Премия", date: Self.now, updatedAt: Self.now, deletedAt: nil),
                WireEntry(id: localID, kind: .expense, amountMinor: 45_000, categoryID: nil, note: "Обед", date: Self.now, updatedAt: Self.now.addingTimeInterval(30), deletedAt: Self.now.addingTimeInterval(30)),
                WireEntry(id: remoteExpenseID, kind: .expense, amountMinor: 32_000, categoryID: remoteCategory.id, note: "Кофе", date: Self.now, updatedAt: Self.now, deletedAt: nil),
            ],
            meta: remoteMeta
        )
        responses.withLock { $0.append((200, try! encoder.encode(secondResponse))) }

        await engine.syncNow()

        #expect(engine.rev == 9)
        #expect(store.data.dirtyEntryIDs.isEmpty)
        #expect(engine.phase == .synced(Self.now))
        // Local tombstone hides the 45 000 expense; local "Метро" plus the remote
        // expense are live (7 500 + 32 000 = 39 500), remote income is live too.
        #expect(store.expenses.count == 2)
        let remoteExpense = try #require(store.expenses.first { $0.id == remoteExpenseID })
        #expect(remoteExpense.note == "Кофе")
        #expect(store.todayTotalMinor == 39_500)
        #expect(store.incomes.count == 1)
        #expect(store.todayIncomeMinor == 500_000)
        #expect(store.categoryLabel(for: remoteExpense).name == "Кафе")
        #expect(store.sourceLabel(for: store.incomes[0]).name == "Без источника")
        #expect(store.currencySymbol == "$")
        #expect(store.categories.map(\.name) == ["Кафе"])
        #expect(store.data.metaDirty == false)

        // The second request resumed from rev 7 and carried only the new local entry.
        let secondRequest = try #require(requests.withLock { $0.count >= 2 ? $0[1] : nil })
        #expect(secondRequest.since == 7)
        #expect(secondRequest.entries.map(\.note) == ["Метро"])
        MockURLProtocol.handler = nil
    }

    @Test("Network failure keeps entries dirty and reports VPN hint; retry succeeds")
    func failureThenRetry() async throws {
        let (store, engine, _, _) = Self.makeFixture()
        let encoder = makeEncoder()
        let decoder = makeDecoder()

        let phaseControl = Locked(0)
        let requests = Locked<[SyncRequestBody]>([])
        MockURLProtocol.handler = { request in
            let body = try decoder.decode(SyncRequestBody.self, from: request.capturedBody ?? Data())
            requests.withLock { $0.append(body) }
            let attempt = phaseControl.withLock { value -> Int in
                value += 1
                return value
            }
            if attempt == 1 {
                throw URLError(.cannotConnectToHost)
            }
            return (200, try encoder.encode(SyncResponseBody(rev: 3, entries: [], meta: nil)))
        }

        store.add(amountMinor: 10_000, categoryID: nil, note: "Такси", at: Self.now)
        let entryID = try #require(store.expenses.first?.id)
        engine.configure(serverURLString: Self.urlString, token: "secret-token", enabled: true)

        #expect(await Self.waitUntil {
            if case .failed = engine.phase { return true }
            return false
        })
        #expect(engine.phase == .failed("Сервер недоступен — включи VPN?"))
        // Nothing lost: entry still visible and still pending.
        #expect(store.expenses.count == 1)
        #expect(store.data.dirtyEntryIDs == [entryID])
        #expect(engine.rev == 0)

        await engine.syncNow()
        #expect(engine.phase == .synced(Self.now))
        #expect(engine.rev == 3)
        #expect(store.data.dirtyEntryIDs.isEmpty)
        // The retry re-sent the same entry from rev 0.
        let retryRequest = try #require(requests.withLock { $0.count >= 2 ? $0[1] : nil })
        #expect(retryRequest.since == 0)
        #expect(retryRequest.entries.map(\.id) == [entryID])

        // Delete -> tombstone is pushed too.
        store.delete(id: entryID)
        await engine.syncNow()
        let deleteRequest = try #require(requests.withLock { $0.count >= 3 ? $0[2] : nil })
        #expect(deleteRequest.entries.count == 1)
        #expect(deleteRequest.entries.first?.id == entryID)
        #expect(deleteRequest.entries.first?.deletedAt != nil)
        #expect(store.data.dirtyEntryIDs.isEmpty)
        #expect(store.expenses.isEmpty)
        MockURLProtocol.handler = nil
    }

    @Test("Edited entry is pushed with a newer stamp and a newer remote edit is applied")
    func edits() async throws {
        let (store, engine, _, _) = Self.makeFixture()
        let encoder = makeEncoder()
        let decoder = makeDecoder()
        let requests = Locked<[SyncRequestBody]>([])
        let responses = Locked<[(Int, Data)]>([])
        MockURLProtocol.handler = { request in
            let body = try decoder.decode(SyncRequestBody.self, from: request.capturedBody ?? Data())
            requests.withLock { $0.append(body) }
            let response: (Int, Data)? = responses.withLock { $0.isEmpty ? nil : $0.removeFirst() }
            guard let response else { throw URLError(.badServerResponse) }
            return response
        }

        store.add(amountMinor: 10_000, categoryID: nil, note: "Такси", at: Self.now)
        let entryID = try #require(store.expenses.first?.id)
        responses.withLock { $0.append((200, try! encoder.encode(SyncResponseBody(rev: 1, entries: [], meta: nil)))) }
        engine.configure(serverURLString: Self.urlString, token: "secret-token", enabled: true)
        #expect(await Self.waitUntil { Self.isSynced(engine) })
        #expect(store.data.dirtyEntryIDs.isEmpty)
        let createdStamp = try #require(store.data.expenses.first?.updatedAt)

        // Local edit queues the entry again; the next request carries the new values.
        #expect(store.updateExpense(id: entryID, amountMinor: 12_500, categoryID: nil, note: "Такси ночью"))
        #expect(store.data.dirtyEntryIDs == [entryID])
        responses.withLock { $0.append((200, try! encoder.encode(SyncResponseBody(rev: 2, entries: [], meta: nil)))) }
        await engine.syncNow()
        let editRequest = try #require(requests.withLock { $0.last })
        #expect(editRequest.since == 1)
        #expect(editRequest.entries.count == 1)
        #expect(editRequest.entries.first?.id == entryID)
        #expect(editRequest.entries.first?.amountMinor == 12_500)
        #expect(editRequest.entries.first?.note == "Такси ночью")
        #expect((editRequest.entries.first?.updatedAt ?? .distantPast) > createdStamp)
        #expect(store.data.dirtyEntryIDs.isEmpty)

        // A newer edit from another device replaces the local copy; totals follow.
        let remoteEdit = SyncResponseBody(
            rev: 3,
            entries: [WireEntry(id: entryID, kind: .expense, amountMinor: 15_000, categoryID: nil, note: "Такси (с телефона)", date: Self.now, updatedAt: Self.now.addingTimeInterval(120), deletedAt: nil)],
            meta: nil
        )
        responses.withLock { $0.append((200, try! encoder.encode(remoteEdit))) }
        await engine.syncNow()
        #expect(store.expenses.first?.amountMinor == 15_000)
        #expect(store.expenses.first?.note == "Такси (с телефона)")
        #expect(store.todayTotalMinor == 15_000)
        #expect(engine.rev == 3)
        MockURLProtocol.handler = nil
    }

    @Test("401 reports an invalid token and keeps local changes")
    func unauthorized() async throws {
        let (store, engine, _, _) = Self.makeFixture()
        MockURLProtocol.handler = { _ in
            (401, Data("{\"error\":\"unauthorized\"}".utf8))
        }
        store.add(amountMinor: 5_000, categoryID: nil, note: "", at: Self.now)
        engine.configure(serverURLString: Self.urlString, token: "wrong-token", enabled: true)

        #expect(await Self.waitUntil { engine.phase == .failed("Неверный токен") })
        #expect(store.data.dirtyEntryIDs.count == 1)
        #expect(store.expenses.count == 1)
        MockURLProtocol.handler = nil
    }

    @Test("Server errors and invalid configuration are reported clearly")
    func errorMessages() async throws {
        let (store, engine, _, _) = Self.makeFixture()
        MockURLProtocol.handler = { _ in
            (500, Data("{\"error\":\"disk full\"}".utf8))
        }
        store.add(amountMinor: 5_000, categoryID: nil, note: "", at: Self.now)
        engine.configure(serverURLString: Self.urlString, token: "secret-token", enabled: true)
        #expect(await Self.waitUntil { engine.phase == .failed("Ошибка сервера: disk full") })

        // Empty token.
        engine.configure(serverURLString: Self.urlString, token: "   ", enabled: true)
        #expect(await Self.waitUntil { engine.phase == .failed("Укажи токен синхронизации") })

        // Empty and broken URL.
        engine.configure(serverURLString: "   ", token: "secret-token", enabled: true)
        #expect(await Self.waitUntil { engine.phase == .failed("Укажи адрес сервера") })
        engine.configure(serverURLString: "not a url", token: "secret-token", enabled: true)
        #expect(await Self.waitUntil { engine.phase == .failed("Некорректный адрес сервера") })

        // Disabled engine never syncs.
        engine.configure(serverURLString: Self.urlString, token: "secret-token", enabled: false)
        #expect(engine.phase == .disabled)
        await engine.syncNow()
        #expect(engine.phase == .disabled)
        MockURLProtocol.handler = nil
    }

    @Test("Older server meta does not override local settings")
    func metaLastWriteWins() async throws {
        let (store, engine, _, _) = Self.makeFixture()
        let encoder = makeEncoder()
        store.setCurrencySymbol("€")
        store.setBudget(categoryID: nil, limitMinor: 300_000)
        let localMetaStamp = store.data.metaUpdatedAt
        let remoteCategoryID = UUID()
        let remoteBudgets = [
            Budget(categoryID: nil, limitMinor: 700_000),
            Budget(categoryID: remoteCategoryID, limitMinor: 50_000),
        ]

        let responses = Locked<[Data]>([])
        let olderResponse = SyncResponseBody(
            rev: 4,
            entries: [],
            meta: WireMeta(
                currencySymbol: "old",
                categories: [Category(name: "Старое", emoji: "🕰")],
                incomeCategories: [],
                budgets: [Budget(categoryID: nil, limitMinor: 111)],
                updatedAt: localMetaStamp.addingTimeInterval(-100)
            )
        )
        let newerResponse = SyncResponseBody(
            rev: 5,
            entries: [],
            meta: WireMeta(
                currencySymbol: "$",
                categories: [Category(id: remoteCategoryID, name: "Новое", emoji: "✨")],
                incomeCategories: [],
                budgets: remoteBudgets,
                updatedAt: localMetaStamp.addingTimeInterval(100)
            )
        )
        responses.withLock {
            $0.append(try! encoder.encode(olderResponse))
            $0.append(try! encoder.encode(newerResponse))
        }
        MockURLProtocol.handler = { _ in
            let data = responses.withLock { $0.removeFirst() }
            return (200, data)
        }

        engine.configure(serverURLString: Self.urlString, token: "secret-token", enabled: true)
        #expect(await Self.waitUntil { Self.isSynced(engine) })
        #expect(store.currencySymbol == "€")
        #expect(store.categories.count == 6)
        #expect(store.budgets == [Budget(categoryID: nil, limitMinor: 300_000)])
        #expect(store.data.metaUpdatedAt == localMetaStamp)
        #expect(store.data.metaDirty == true)

        await engine.syncNow()
        #expect(store.currencySymbol == "$")
        #expect(store.categories.map(\.name) == ["Новое"])
        #expect(store.budgets == remoteBudgets)
        // Dates travel as JSON doubles, so compare with a sub-millisecond tolerance.
        #expect(abs(store.data.metaUpdatedAt.timeIntervalSince(localMetaStamp.addingTimeInterval(100))) < 0.0005)
        #expect(store.data.metaDirty == false)
        #expect(engine.rev == 5)
        MockURLProtocol.handler = nil
    }

    @Test("Configuration persists across launches and a new server URL re-queues everything")
    func configurationPersistence() async throws {
        let (store, engine, tokenStore, stateURL) = Self.makeFixture()
        let decoder = makeDecoder()
        let requests = Locked<[SyncRequestBody]>([])

        MockURLProtocol.handler = { request in
            let body = try decoder.decode(SyncRequestBody.self, from: request.capturedBody ?? Data())
            requests.withLock { $0.append(body) }
            return (200, #"{"rev":\#(body.since + 1),"entries":[],"meta":null}"#.data(using: .utf8)!)
        }

        store.add(amountMinor: 1_000, categoryID: nil, note: "one", at: Self.now)
        engine.configure(serverURLString: Self.urlString, token: "secret-token", enabled: true)
        #expect(await Self.waitUntil { Self.isSynced(engine) })
        #expect(engine.rev == 1)
        #expect(store.data.dirtyEntryIDs.isEmpty)

        // "Relaunch": a new engine with the same state file and token store.
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let second = SyncEngine(
            store: store,
            stateURL: stateURL,
            tokenStore: tokenStore,
            session: URLSession(configuration: config),
            clock: { Self.now }
        )
        #expect(second.enabled)
        #expect(second.serverURLString == Self.urlString)
        #expect(second.rev == 1)
        #expect(second.token == "secret-token")

        // Switching to another server resets rev and re-queues every local entry.
        second.configure(serverURLString: "http://192.0.2.20:9999", token: "secret-token", enabled: true)
        #expect(await Self.waitUntil { Self.isSynced(second) })
        #expect(second.rev == 1)
        let lastRequest = try #require(requests.withLock { $0.last })
        #expect(lastRequest.since == 0)
        #expect(lastRequest.entries.map(\.note) == ["one"])
        #expect(store.data.dirtyEntryIDs.isEmpty)
        MockURLProtocol.handler = nil
    }
}
