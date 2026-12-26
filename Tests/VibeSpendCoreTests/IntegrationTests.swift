import Darwin
import Foundation
import Testing
@testable import VibeSpendCore

/// Starts the real server/server.py (stdlib Python) on a random localhost port.
enum TestServer {
    static let token = "integration-token-0123456789"

    static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func pythonAvailable() -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "--version"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        utcCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    static func freePort() -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return 0 }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
        }
        guard bound == 0 else { return 0 }
        var result = sockaddr_in()
        var resultSize = size
        let named = withUnsafeMutablePointer(to: &result) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &resultSize) }
        }
        guard named == 0 else { return 0 }
        return Int(UInt16(bigEndian: result.sin_port))
    }

    final class RunningServer: @unchecked Sendable {
        let process: Process
        let port: Int
        let dataDir: URL

        init(process: Process, port: Int, dataDir: URL) {
            self.process = process
            self.port = port
            self.dataDir = dataDir
        }

        func stop() {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            try? FileManager.default.removeItem(at: dataDir)
        }
    }

    static func start() async throws -> RunningServer {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeSpendITServer-\(UUID().uuidString)", isDirectory: true)
        let port = freePort()
        precondition(port > 0, "could not allocate a port")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "python3", repoRoot().appendingPathComponent("server/server.py").path,
            "--host", "127.0.0.1",
            "--port", String(port),
            "--data-dir", dataDir.path,
            "--static", repoRoot().appendingPathComponent("server/static").path,
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["VIBESPEND_TOKEN"] = token
        environment["PYTHONDONTWRITEBYTECODE"] = "1"
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()

        let healthURL = URL(string: "http://127.0.0.1:\(port)/health")!
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if let (_, response) = try? await URLSession.shared.data(from: healthURL),
               let http = response as? HTTPURLResponse, http.statusCode == 200 {
                return RunningServer(process: process, port: port, dataDir: dataDir)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        process.terminate()
        throw NSError(domain: "TestServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "server did not start"])
    }
}

@MainActor
private final class Device {
    let store: ExpenseStore
    let engine: SyncEngine
    let tokenStore: InMemoryTokenStore

    init(name: String, root: URL, baseURL: URL, token: String, now: Date) {
        let directory = root.appendingPathComponent(name, isDirectory: true)
        let store = ExpenseStore(
            fileURL: directory.appendingPathComponent("store.json"),
            calendar: TestServer.utcCalendar(),
            clock: { now }
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 3
        configuration.timeoutIntervalForResource = 5
        let tokenStore = InMemoryTokenStore()
        let engine = SyncEngine(
            store: store,
            stateURL: directory.appendingPathComponent("sync.json"),
            tokenStore: tokenStore,
            session: URLSession(configuration: configuration),
            clock: { now }
        )
        self.store = store
        self.engine = engine
        self.tokenStore = tokenStore
        engine.configure(serverURLString: baseURL.absoluteString, token: token, enabled: true)
    }

    /// Waits for the sync kicked off by configure()/requestSync() to finish.
    func settle() async throws {
        try await Task.sleep(for: .milliseconds(80))
        var attempts = 0
        while engine.phase == .syncing && attempts < 300 {
            try await Task.sleep(for: .milliseconds(20))
            attempts += 1
        }
    }

    /// Performs a full sync round and waits until it is done.
    func sync() async throws {
        try await settle()
        await engine.syncNow()
        try await settle()
    }
}

@MainActor
@Suite("Sync against the real Python server")
struct RealServerIntegrationTests {
    @Test(.enabled(if: TestServer.pythonAvailable()))
    func twoDevicesStayInSync() async throws {
        let server = try await TestServer.start()
        defer { server.stop() }
        let baseURL = URL(string: "http://127.0.0.1:\(server.port)")!
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeSpendIT-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let now = TestServer.date(2026, 12, 26, 15)
        let mac = Device(name: "mac", root: root, baseURL: baseURL, token: TestServer.token, now: now)
        let phone = Device(name: "phone", root: root, baseURL: baseURL, token: TestServer.token, now: now)

        // --- Mac adds an expense and an income, uploads them.
        let foodID = try #require(mac.store.categories.first { $0.name == "Еда" }?.id)
        let salaryID = try #require(mac.store.incomeCategories.first { $0.name == "Зарплата" }?.id)
        mac.store.add(amountMinor: 45_000, categoryID: foodID, note: "Обед", at: now)
        mac.store.addIncome(amountMinor: 12_000_000, sourceID: salaryID, note: "Зарплата", at: now)
        try await mac.sync()
        #expect(mac.engine.phase == .synced(now))
        #expect(mac.store.data.dirtyEntryIDs.isEmpty)
        #expect(mac.engine.rev > 0)

        // --- Phone pulls them.
        try await phone.sync()
        #expect(phone.engine.phase == .synced(now))
        #expect(phone.store.expenses.count == 1)
        #expect(phone.store.incomes.count == 1)
        #expect(phone.store.todayTotalMinor == 45_000)
        #expect(phone.store.todayIncomeMinor == 12_000_000)
        #expect(phone.store.todayBalanceMinor == 12_000_000 - 45_000)
        #expect(phone.store.expenses.first?.note == "Обед")
        #expect(phone.store.categoryLabel(for: phone.store.expenses[0]).name == "Еда")
        #expect(phone.store.sourceLabel(for: phone.store.incomes[0]).name == "Зарплата")
        #expect(phone.store.currencySymbol == "₽")
        #expect(phone.engine.rev == mac.engine.rev || phone.engine.rev >= mac.engine.rev)

        // --- Mac deletes the expense (tombstone); phone stops seeing it.
        let macExpenseID = try #require(mac.store.expenses.first?.id)
        mac.store.delete(id: macExpenseID)
        #expect(mac.store.expenses.isEmpty)
        try await mac.sync()
        #expect(mac.store.data.dirtyEntryIDs.isEmpty)

        try await phone.sync()
        #expect(phone.store.expenses.isEmpty)
        #expect(phone.store.data.expenses.count == 1) // tombstone arrived
        #expect(phone.store.todayTotalMinor == 0)
        #expect(phone.store.todayBalanceMinor == 12_000_000)
        #expect(phone.store.incomes.count == 1)

        // --- Phone adds an expense using its synced category, then edits it; Mac sees both.
        let phoneFoodID = try #require(phone.store.categories.first { $0.name == "Еда" }?.id)
        phone.store.add(amountMinor: 7_500, categoryID: phoneFoodID, note: "Метро", at: now)
        try await phone.sync()
        #expect(phone.store.data.dirtyEntryIDs.isEmpty)

        let metroID = try #require(phone.store.expenses.first?.id)
        #expect(phone.store.updateExpense(id: metroID, amountMinor: 8_500, categoryID: phoneFoodID, note: "  Метро (правка)  "))
        #expect(phone.store.todayTotalMinor == 8_500)
        #expect(phone.store.data.dirtyEntryIDs == [metroID])
        try await phone.sync()
        #expect(phone.store.data.dirtyEntryIDs.isEmpty)

        try await mac.sync()
        #expect(mac.store.expenses.count == 1)
        #expect(mac.store.expenses.first?.id == metroID)
        #expect(mac.store.expenses.first?.note == "Метро (правка)")
        #expect(mac.store.todayTotalMinor == 8_500)
        #expect(mac.store.categoryLabel(for: mac.store.expenses[0]).name == "Еда")
        #expect(mac.store.incomes.count == 1)

        // --- Mac edits the same entry again; the phone gets the newer version.
        #expect(mac.store.updateExpense(id: metroID, amountMinor: 9_000, categoryID: phoneFoodID, note: "Метро (с Mac)"))
        try await mac.sync()
        try await phone.sync()
        #expect(phone.store.expenses.first?.amountMinor == 9_000)
        #expect(phone.store.expenses.first?.note == "Метро (с Mac)")
        #expect(phone.store.todayTotalMinor == 9_000)

        // --- Phone changes the currency; Mac picks it up via meta LWW.
        phone.store.setCurrencySymbol("$")
        try await phone.sync()
        try await mac.sync()
        #expect(mac.store.currencySymbol == "$")
        #expect(mac.store.menuBarTitle == "−90 $")

        // --- Mac adds a category, phone receives it.
        let cafe = try #require(mac.store.addCategory(name: "Кафе", emoji: "☕️"))
        mac.store.add(amountMinor: 30_000, categoryID: cafe.id, note: "Латте", at: now)
        try await mac.sync()
        try await phone.sync()
        #expect(phone.store.categories.contains { $0.name == "Кафе" })
        #expect(phone.store.expenses.count == 2)
        #expect(phone.store.todayTotalMinor == 39_000)
        let latte = try #require(phone.store.expenses.first { $0.note == "Латте" })
        #expect(phone.store.categoryLabel(for: latte).name == "Кафе")

        // --- Mac sets monthly budgets; phone receives them and computes progress.
        mac.store.setBudget(categoryID: nil, limitMinor: 100_000)     // 1 000 $
        mac.store.setBudget(categoryID: cafe.id, limitMinor: 25_000)  // 250 $ — "Латте" (300 $) is over
        try await mac.sync()
        try await phone.sync()
        #expect(phone.store.budgets.count == 2)
        let phoneProgress = phone.store.budgetProgress()
        #expect(phoneProgress.count == 2)
        #expect(phoneProgress[0].budget.categoryID == nil)
        #expect(phoneProgress[0].spentMinor == 39_000) // "Метро" 9 000 + "Латте" 30 000
        #expect(phoneProgress[0].remainingMinor == 61_000)
        #expect(phoneProgress[0].isOver == false)
        let cafeProgress = try #require(phoneProgress.first { $0.budget.categoryID == cafe.id })
        #expect(cafeProgress.spentMinor == 30_000)
        #expect(cafeProgress.isOver == true)
        #expect(cafeProgress.remainingMinor == -5_000)
        // Mac computes the same progress locally.
        #expect(mac.store.budgetProgress().first?.spentMinor == 39_000)

        // --- The server holds 4 rows: income, tombstone, "Метро" (phone) and "Латте" (mac).
        var request = URLRequest(url: baseURL.appendingPathComponent("api/state"))
        request.setValue("Bearer \(TestServer.token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let state = try decoder.decode(SyncStateProbe.self, from: data)
        #expect(state.entries.count == 4)
        #expect(state.entries.filter { $0.deletedAt == nil }.count == 3)
        #expect(state.entries.filter { $0.deletedAt != nil }.count == 1)
        #expect(state.meta?.currencySymbol == "$")
        #expect(state.meta?.budgets?.count == 2)
        #expect(state.meta?.budgets?.contains { $0.categoryID == nil && $0.limitMinor == 100_000 } == true)
        #expect(state.meta?.budgets?.contains { $0.categoryID == cafe.id && $0.limitMinor == 25_000 } == true)

        // --- Wrong token fails cleanly and changes nothing locally.
        let stranger = Device(name: "stranger", root: root, baseURL: baseURL, token: "wrong-token-000000", now: now)
        try await stranger.settle()
        #expect(stranger.engine.phase == .failed("Неверный токен"))
        #expect(stranger.store.expenses.isEmpty)
    }
}

private struct SyncStateProbe: Codable {
    struct Entry: Codable {
        let id: UUID
        let amountMinor: Int
        let note: String
        let deletedAt: Date?
    }
    struct Meta: Codable {
        struct Budget: Codable {
            let categoryID: UUID?
            let limitMinor: Int
        }
        let currencySymbol: String
        let budgets: [Budget]?
    }
    let rev: Int
    let entries: [Entry]
    let meta: Meta?
}
