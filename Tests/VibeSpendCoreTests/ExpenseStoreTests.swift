import Foundation
import Testing
@testable import VibeSpendCore

@MainActor
@Suite("ExpenseStore")
struct ExpenseStoreTests {
    // MARK: - Fixtures

    private static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private static func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        utcCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func temporaryFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeSpendTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("store.json")
    }

    private static func makeStore(
        fileURL: URL,
        now: Date,
        calendar: Calendar = utcCalendar()
    ) -> ExpenseStore {
        ExpenseStore(fileURL: fileURL, calendar: calendar, clock: { now })
    }

    // MARK: - Basics

    @Test("Fresh store starts with defaults and zero totals")
    func defaults() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        #expect(store.expenses.isEmpty)
        #expect(store.incomes.isEmpty)
        #expect(store.categories.count == 6)
        #expect(store.incomeCategories.map(\.name) == ["Зарплата", "Фриланс", "Подарки", "Прочее"])
        #expect(store.currencySymbol == "₽")
        #expect(store.menuBarMode == .spending)
        #expect(store.todayTotalMinor == 0)
        #expect(store.monthTotalMinor == 0)
        #expect(store.todayIncomeMinor == 0)
        #expect(store.monthIncomeMinor == 0)
        #expect(store.todayBalanceMinor == 0)
        #expect(store.menuBarTitle == "0 ₽")
        #expect(store.history().isEmpty)
        #expect(store.data.version == StoreData.currentVersion)
    }

    @Test("Adding expenses updates today and month totals")
    func totals() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26, 15))
        let categoryID = store.categories.first?.id

        store.add(amountMinor: 50_000, categoryID: categoryID, note: "Обед", at: Self.date(2026, 12, 26, 13))
        store.add(amountMinor: 25_000, categoryID: categoryID, note: "", at: Self.date(2026, 12, 26, 9))
        store.add(amountMinor: 10_000, categoryID: categoryID, note: "Вчера", at: Self.date(2026, 12, 25, 20))
        store.add(amountMinor: 30_000, categoryID: categoryID, note: "Ноябрь", at: Self.date(2026, 11, 30, 23, 59))

        #expect(store.todayTotalMinor == 75_000)
        #expect(store.monthTotalMinor == 85_000)
        #expect(store.menuBarTitle == "−750 ₽")
        #expect(store.todayExpenses().count == 2)
        #expect(store.todayExpenses().first?.note == "Обед")
    }

    @Test("Rejects non-positive expenses and incomes")
    func rejectsNonPositive() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        #expect(store.add(amountMinor: 0, categoryID: nil, note: "") == nil)
        #expect(store.add(amountMinor: -100, categoryID: nil, note: "") == nil)
        #expect(store.addIncome(amountMinor: 0, sourceID: nil, note: "") == nil)
        #expect(store.addIncome(amountMinor: -500, sourceID: nil, note: "") == nil)
        #expect(store.expenses.isEmpty)
        #expect(store.incomes.isEmpty)
    }

    @Test("Deleting an expense recalculates totals and persists")
    func deleteRecalculates() {
        let url = Self.temporaryFileURL()
        let store = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        let categoryID = store.categories.first?.id
        let first = store.add(amountMinor: 40_000, categoryID: categoryID, note: "Первая", at: Self.date(2026, 12, 26, 10))!
        store.add(amountMinor: 15_000, categoryID: categoryID, note: "Вторая", at: Self.date(2026, 12, 26, 11))
        #expect(store.todayTotalMinor == 55_000)

        store.delete(id: first.id)
        #expect(store.expenses.count == 1)
        #expect(store.todayTotalMinor == 15_000)
        #expect(store.monthTotalMinor == 15_000)
        #expect(store.menuBarTitle == "−150 ₽")

        // Deleting a missing id is a no-op.
        store.delete(id: UUID())
        #expect(store.expenses.count == 1)

        let reloaded = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        #expect(reloaded.expenses.count == 1)
        #expect(reloaded.todayTotalMinor == 15_000)
    }

    // MARK: - Incomes

    @Test("Incomes update income totals, balance and menu bar modes")
    func incomesAndMenuBarModes() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26, 15))
        let salaryID = store.incomeCategories.first!.id
        let foodID = store.categories.first!.id

        store.add(amountMinor: 25_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 26, 13))
        store.add(amountMinor: 10_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 25, 13))
        let income = store.addIncome(amountMinor: 100_000, sourceID: salaryID, note: "  Зарплата  ", at: Self.date(2026, 12, 26, 10))!

        #expect(income.note == "Зарплата")
        #expect(store.todayIncomeMinor == 100_000)
        #expect(store.monthIncomeMinor == 100_000)
        #expect(store.todayBalanceMinor == 75_000)
        #expect(store.monthBalanceMinor == 65_000)
        #expect(store.todayIncomes().count == 1)

        // Default mode keeps the original spending title.
        #expect(store.menuBarTitle == "−250 ₽")

        store.setMenuBarMode(.balance)
        #expect(store.menuBarMode == .balance)
        #expect(store.menuBarTitle == "+750 ₽")

        store.addIncome(amountMinor: 5_000, sourceID: salaryID, note: "", at: Self.date(2026, 12, 26, 14))
        store.add(amountMinor: 90_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 26, 14, 30))
        #expect(store.todayBalanceMinor == -10_000)
        #expect(store.monthBalanceMinor == -20_000)
        #expect(store.menuBarTitle == "−100 ₽")

        store.setMenuBarMode(.spending)
        #expect(store.menuBarTitle == "−1 150 ₽")

        #expect(store.signedString(minor: 75_000) == "+750 ₽")
        #expect(store.signedString(minor: -10_000) == "−100 ₽")
        #expect(store.signedString(minor: 0) == "0 ₽")

        // Empty day in balance mode shows a plain zero.
        let empty = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        empty.setMenuBarMode(.balance)
        #expect(empty.menuBarTitle == "0 ₽")
    }

    @Test("Deleting an income recalculates totals and persists")
    func deleteIncomeRecalculates() {
        let url = Self.temporaryFileURL()
        let store = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        let sourceID = store.incomeCategories.first?.id
        let first = store.addIncome(amountMinor: 100_000, sourceID: sourceID, note: "Аванс", at: Self.date(2026, 12, 26, 10))!
        store.addIncome(amountMinor: 20_000, sourceID: sourceID, note: "Кэшбэк", at: Self.date(2026, 12, 26, 11))
        #expect(store.todayIncomeMinor == 120_000)

        store.deleteIncome(id: first.id)
        #expect(store.incomes.count == 1)
        #expect(store.todayIncomeMinor == 20_000)
        #expect(store.monthIncomeMinor == 20_000)
        #expect(store.todayBalanceMinor == 20_000)

        store.deleteIncome(id: UUID())
        #expect(store.incomes.count == 1)

        let reloaded = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        #expect(reloaded.incomes.count == 1)
        #expect(reloaded.todayIncomeMinor == 20_000)
    }

    @Test("Income sources: validation, deletion and fallback label")
    func incomeSources() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        #expect(store.addIncomeSource(name: "   ", emoji: "🔥") == nil)

        let unnamedEmoji = store.addIncomeSource(name: "Кэшбэк", emoji: "  ")!
        #expect(unnamedEmoji.emoji == "🏷️")

        let dividends = store.addIncomeSource(name: "Дивиденды", emoji: "💰")!
        let income = store.addIncome(amountMinor: 30_000, sourceID: dividends.id, note: "")!
        #expect(store.sourceLabel(for: income).name == "Дивиденды")
        #expect(store.sourceLabel(for: income).emoji == "💰")

        store.deleteIncomeSource(id: dividends.id)
        #expect(!store.incomeCategories.contains { $0.id == dividends.id })
        // The income survives and falls back to "Без источника".
        #expect(store.incomes.count == 1)
        #expect(store.todayIncomeMinor == 30_000)
        let label = store.sourceLabel(for: store.incomes[0])
        #expect(label.name == "Без источника")
        #expect(label.emoji == "❔")
    }

    // MARK: - Persistence

    @Test("Data round-trips through disk, including incomes, settings and sources")
    func persistenceRoundTrip() {
        let url = Self.temporaryFileURL()
        let store = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        store.setCurrencySymbol("$")
        store.setMenuBarMode(.balance)
        let customCategory = store.addCategory(name: "  Кофе  ", emoji: "☕️")!
        #expect(customCategory.name == "Кофе")
        #expect(customCategory.emoji == "☕️")
        let customSource = store.addIncomeSource(name: "  Дивиденды  ", emoji: "💰")!
        #expect(customSource.name == "Дивиденды")
        store.add(amountMinor: 12_345, categoryID: customCategory.id, note: "  латте  ", at: Self.date(2026, 12, 26, 8, 30))
        store.addIncome(amountMinor: 150_000, sourceID: customSource.id, note: "  премия  ", at: Self.date(2026, 12, 26, 9))

        let reloaded = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        #expect(reloaded.data == store.data)
        #expect(reloaded.currencySymbol == "$")
        #expect(reloaded.menuBarMode == .balance)
        #expect(reloaded.categories.contains { $0.name == "Кофе" })
        #expect(reloaded.incomeCategories.contains { $0.name == "Дивиденды" })
        #expect(reloaded.expenses.first?.note == "латте")
        #expect(reloaded.incomes.first?.note == "премия")
        #expect(reloaded.todayIncomeMinor == 150_000)
        // Balance: 150 000 − 12 345 = 137 655 minor units.
        #expect(reloaded.menuBarTitle == "+1 376,55 $")
    }

    @Test("Category management: validation, deletion and fallback label")
    func categories() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        #expect(store.addCategory(name: "   ", emoji: "🔥") == nil)

        let unnamedEmoji = store.addCategory(name: "Без эмодзи", emoji: "  ")!
        #expect(unnamedEmoji.emoji == "🏷️")

        let coffee = store.addCategory(name: "Кофе", emoji: "☕️")!
        let expense = store.add(amountMinor: 20_000, categoryID: coffee.id, note: "")!
        #expect(store.categoryLabel(for: expense).name == "Кофе")

        store.deleteCategory(id: coffee.id)
        #expect(!store.categories.contains { $0.id == coffee.id })
        // The expense survives and falls back to "Без категории".
        #expect(store.expenses.count == 1)
        #expect(store.todayTotalMinor == 20_000)
        #expect(store.categoryLabel(for: store.expenses[0]).name == "Без категории")
        #expect(store.categoryLabel(for: store.expenses[0]).emoji == "❔")
    }

    @Test("Currency symbol is trimmed, limited and ignored when empty")
    func currencySymbol() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        store.setCurrencySymbol("   ")
        #expect(store.currencySymbol == "₽")
        store.setCurrencySymbol("  €  ")
        #expect(store.currencySymbol == "€")
        store.setCurrencySymbol("руб.")
        #expect(store.currencySymbol == "руб.")
        store.setCurrencySymbol("доллар")
        #expect(store.currencySymbol == "долл")
    }

    @Test("History merges expenses and incomes by month and day with net totals")
    func historyMergesIncomesAndExpenses() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        let foodID = store.categories.first!.id
        let salaryID = store.incomeCategories.first!.id

        store.add(amountMinor: 10_000, categoryID: foodID, note: "Ноябрь", at: Self.date(2026, 11, 30, 23, 59))
        store.addIncome(amountMinor: 5_000, sourceID: salaryID, note: "Подарок", at: Self.date(2026, 12, 25, 12))
        store.add(amountMinor: 30_000, categoryID: foodID, note: "утро", at: Self.date(2026, 12, 26, 9))
        store.addIncome(amountMinor: 100_000, sourceID: salaryID, note: "Зарплата", at: Self.date(2026, 12, 26, 10))
        store.add(amountMinor: 20_000, categoryID: foodID, note: "вечер", at: Self.date(2026, 12, 26, 21))

        let history = store.history()
        #expect(history.count == 2)

        let december = history[0]
        #expect(december.monthStart == Self.date(2026, 12, 1, 0))
        #expect(december.expenseMinor == 50_000)
        #expect(december.incomeMinor == 105_000)
        #expect(december.netMinor == 55_000)
        #expect(december.days.count == 2)

        let dec26 = december.days[0]
        #expect(dec26.day == Self.date(2026, 12, 26, 0))
        #expect(dec26.expenseMinor == 50_000)
        #expect(dec26.incomeMinor == 100_000)
        #expect(dec26.netMinor == 50_000)
        #expect(dec26.items.map(\.note) == ["вечер", "Зарплата", "утро"])
        #expect(dec26.items.map(\.kind) == [.expense, .income, .expense])
        #expect(dec26.items.map(\.title) == ["Еда", "Зарплата", "Еда"])

        let dec25 = december.days[1]
        #expect(dec25.expenseMinor == 0)
        #expect(dec25.incomeMinor == 5_000)
        #expect(dec25.netMinor == 5_000)
        #expect(dec25.items.count == 1)

        let november = history[1]
        #expect(november.monthStart == Self.date(2026, 11, 1, 0))
        #expect(november.expenseMinor == 10_000)
        #expect(november.incomeMinor == 0)
        #expect(november.netMinor == -10_000)
        #expect(november.days.count == 1)
    }

    // MARK: - Editing

    @Test("Editing an expense updates fields, totals and re-queues it for sync")
    func editExpense() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26, 15))
        let foodID = store.categories[0].id
        let transportID = store.categories[1].id
        let created = store.add(amountMinor: 40_000, categoryID: foodID, note: "Обед", at: Self.date(2026, 12, 26, 10))!
        store.add(amountMinor: 10_000, categoryID: transportID, note: "Метро", at: Self.date(2026, 12, 26, 11))
        store.markEntriesSynced(store.data.expenses.map { (id: $0.id, updatedAt: $0.updatedAt) })
        #expect(store.data.dirtyEntryIDs.isEmpty)

        let ok = store.updateExpense(id: created.id, amountMinor: 55_000, categoryID: transportID, note: "  Ужин  ")
        #expect(ok)
        let edited = store.expenses.first { $0.id == created.id }!
        #expect(edited.amountMinor == 55_000)
        #expect(edited.categoryID == transportID)
        #expect(edited.note == "Ужин")
        #expect(edited.date == created.date)                 // the entry date is kept
        #expect(edited.updatedAt > created.updatedAt)        // strictly newer even with a frozen clock
        #expect(edited.deletedAt == nil)
        #expect(store.data.dirtyEntryIDs == [created.id])

        #expect(store.todayTotalMinor == 65_000)
        #expect(store.monthTotalMinor == 65_000)
        #expect(store.menuBarTitle == "−650 ₽")
        let item = store.item(for: edited)
        #expect(item.categoryID == transportID)
        #expect(item.title == "Транспорт")
        #expect(item.note == "Ужин")
        #expect(store.history().first?.days.first?.items.first { $0.id == created.id }?.amountMinor == 55_000)

        let reloaded = Self.makeStore(fileURL: store.fileURL, now: Self.date(2026, 12, 26, 15))
        #expect(reloaded.expenses.first { $0.id == created.id }?.amountMinor == 55_000)
        #expect(reloaded.expenses.first { $0.id == created.id }?.note == "Ужин")
        #expect(reloaded.todayTotalMinor == 65_000)
    }

    @Test("Editing rejects unknown or deleted entries and invalid amounts")
    func editRejections() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        let expense = store.add(amountMinor: 10_000, categoryID: nil, note: "Такси", at: Self.date(2026, 12, 26, 9))!
        #expect(store.updateExpense(id: UUID(), amountMinor: 20_000, categoryID: nil, note: "") == false)
        #expect(store.updateExpense(id: expense.id, amountMinor: 0, categoryID: nil, note: "x") == false)
        #expect(store.updateExpense(id: expense.id, amountMinor: -100, categoryID: nil, note: "x") == false)
        #expect(store.expenses.first?.amountMinor == 10_000)
        #expect(store.expenses.first?.note == "Такси")

        store.delete(id: expense.id)
        #expect(store.updateExpense(id: expense.id, amountMinor: 20_000, categoryID: nil, note: "x") == false)
        #expect(store.expenses.isEmpty)
        #expect(store.data.expenses.first?.amountMinor == 10_000)
    }

    @Test("Editing an income updates source, totals and the dirty flag")
    func editIncome() {
        let url = Self.temporaryFileURL()
        let store = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26, 15))
        let salaryID = store.incomeCategories[0].id
        let freelanceID = store.incomeCategories[1].id
        let created = store.addIncome(amountMinor: 100_000, sourceID: salaryID, note: "Аванс", at: Self.date(2026, 12, 26, 10))!
        store.markEntriesSynced(store.data.incomes.map { (id: $0.id, updatedAt: $0.updatedAt) })
        #expect(store.data.dirtyEntryIDs.isEmpty)

        #expect(store.updateIncome(id: created.id, amountMinor: 0, sourceID: salaryID, note: "") == false)
        #expect(store.updateIncome(id: UUID(), amountMinor: 1_000, sourceID: salaryID, note: "") == false)
        #expect(store.updateIncome(id: created.id, amountMinor: 150_000, sourceID: freelanceID, note: "  Премия  ") == true)

        let edited = store.incomes.first { $0.id == created.id }!
        #expect(edited.amountMinor == 150_000)
        #expect(edited.sourceID == freelanceID)
        #expect(edited.note == "Премия")
        #expect(edited.date == created.date)
        #expect(edited.updatedAt > created.updatedAt)
        #expect(store.data.dirtyEntryIDs == [created.id])
        #expect(store.todayIncomeMinor == 150_000)
        #expect(store.todayBalanceMinor == 150_000)
        #expect(store.item(for: edited).title == "Фриланс")
        #expect(store.item(for: edited).categoryID == freelanceID)

        // A deleted income cannot be edited.
        store.deleteIncome(id: created.id)
        #expect(store.updateIncome(id: created.id, amountMinor: 200_000, sourceID: freelanceID, note: "") == false)

        let reloaded = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26, 15))
        #expect(reloaded.incomes.isEmpty)
        #expect(reloaded.data.incomes.first?.amountMinor == 150_000)
        #expect(reloaded.data.incomes.first?.note == "Премия")
    }

    // MARK: - Tombstones, dirty queue and meta stamp

    @Test("Deleting turns an entry into a hidden tombstone and marks it dirty")
    func tombstones() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        let categoryID = store.categories.first?.id
        let expense = store.add(amountMinor: 40_000, categoryID: categoryID, note: "Обед", at: Self.date(2026, 12, 26, 10))!
        let income = store.addIncome(amountMinor: 100_000, sourceID: store.incomeCategories.first?.id, note: "Аванс", at: Self.date(2026, 12, 26, 11))!
        #expect(Set(store.data.dirtyEntryIDs) == Set([expense.id, income.id]))

        store.delete(id: expense.id)
        store.deleteIncome(id: income.id)

        // Tombstones stay in the file...
        #expect(store.data.expenses.count == 1)
        #expect(store.data.incomes.count == 1)
        #expect(store.data.expenses[0].deletedAt != nil)
        #expect(store.data.incomes[0].deletedAt != nil)
        #expect(store.data.expenses[0].updatedAt > expense.updatedAt)
        // ...but are invisible everywhere else.
        #expect(store.expenses.isEmpty)
        #expect(store.incomes.isEmpty)
        #expect(store.todayTotalMinor == 0)
        #expect(store.monthTotalMinor == 0)
        #expect(store.todayIncomeMinor == 0)
        #expect(store.todayBalanceMinor == 0)
        #expect(store.todayExpenses().isEmpty)
        #expect(store.todayIncomes().isEmpty)
        #expect(store.history().isEmpty)
        #expect(store.menuBarTitle == "0 ₽")

        // Deleting twice is a no-op and does not bump the stamp again.
        let stamp = store.data.expenses[0].updatedAt
        store.delete(id: expense.id)
        #expect(store.data.expenses[0].updatedAt == stamp)

        let reloaded = Self.makeStore(fileURL: store.fileURL, now: Self.date(2026, 12, 26))
        #expect(reloaded.expenses.isEmpty)
        #expect(reloaded.data.expenses.count == 1)
        #expect(reloaded.data.dirtyEntryIDs == store.data.dirtyEntryIDs)
    }

    @Test("Changing categories, sources or currency bumps metaUpdatedAt")
    func metaStamp() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        #expect(store.data.metaUpdatedAt == StoreData.defaultMetaUpdatedAt)
        // A fresh store starts with dirty defaults (epoch 0), so they only reach
        // an empty server and never override a real server copy.
        #expect(store.data.metaDirty == true)
        let initial = store.data.metaUpdatedAt
        let addedSource = store.addIncomeSource(name: "Кэшбэк", emoji: "💳")!
        let afterSource = store.data.metaUpdatedAt
        #expect(afterSource > initial)
        #expect(store.data.metaDirty == true)
        store.markMetaSynced()
        #expect(store.data.metaDirty == false)
        store.setCurrencySymbol("$")
        let afterCurrency = store.data.metaUpdatedAt
        #expect(afterCurrency > afterSource)
        #expect(store.data.metaDirty == true)
        store.deleteIncomeSource(id: addedSource.id)
        #expect(store.data.metaUpdatedAt > afterCurrency)
        // Menu bar mode is a per-device preference: it must not touch sync meta.
        let beforeMode = store.data.metaUpdatedAt
        store.setMenuBarMode(.balance)
        #expect(store.data.metaUpdatedAt == beforeMode)
    }

    @Test("applyRemote uses last-write-wins and tombstones hide entries")
    func applyRemoteLastWriteWins() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        let local = store.add(amountMinor: 10_000, categoryID: nil, note: "local", at: Self.date(2026, 12, 26, 10))!
        let localStamp = local.updatedAt

        // Older remote copy is ignored and the local entry stays dirty.
        let older = RemoteEntry(id: local.id, kind: .expense, amountMinor: 99_999, categoryID: nil, note: "old", date: Self.date(2026, 12, 26, 10), updatedAt: localStamp.addingTimeInterval(-5), deletedAt: nil)
        #expect(store.applyRemote([older]) == false)
        #expect(store.expenses.first?.amountMinor == 10_000)
        #expect(store.data.dirtyEntryIDs.contains(local.id))

        // Newer remote copy wins and clears the dirty flag.
        let newer = RemoteEntry(id: local.id, kind: .expense, amountMinor: 20_000, categoryID: nil, note: "new", date: Self.date(2026, 12, 26, 10), updatedAt: localStamp.addingTimeInterval(5), deletedAt: nil)
        #expect(store.applyRemote([newer]) == true)
        #expect(store.expenses.first?.amountMinor == 20_000)
        #expect(store.data.dirtyEntryIDs.isEmpty)

        // Remote income and remote tombstone.
        let incomeID = UUID()
        let remoteIncome = RemoteEntry(id: incomeID, kind: .income, amountMinor: 500_000, categoryID: UUID(), note: "от удалённого источника", date: Self.date(2026, 12, 26, 11), updatedAt: Self.date(2026, 12, 26, 11), deletedAt: nil)
        let remoteTombstone = RemoteEntry(id: local.id, kind: .expense, amountMinor: 20_000, categoryID: nil, note: "new", date: Self.date(2026, 12, 26, 10), updatedAt: localStamp.addingTimeInterval(10), deletedAt: localStamp.addingTimeInterval(10))
        #expect(store.applyRemote([remoteIncome, remoteTombstone]) == true)
        #expect(store.expenses.isEmpty)
        #expect(store.data.expenses.count == 1)
        #expect(store.incomes.count == 1)
        #expect(store.todayIncomeMinor == 500_000)
        #expect(store.sourceLabel(for: store.incomes[0]).name == "Без источника")
        #expect(store.history().flatMap(\.days).flatMap(\.items).count == 1)
    }

    @Test("applyRemoteMeta accepts only newer metadata")
    func applyRemoteMetaLastWriteWins() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        store.setCurrencySymbol("€")
        let localStamp = store.data.metaUpdatedAt
        let remoteCategories = [Category(name: "From phone", emoji: "📱")]

        #expect(store.applyRemoteMeta(categories: remoteCategories, incomeCategories: [], currencySymbol: "$", updatedAt: localStamp.addingTimeInterval(-1)) == false)
        #expect(store.currencySymbol == "€")
        #expect(store.categories.count == 6)

        #expect(store.applyRemoteMeta(categories: remoteCategories, incomeCategories: [], currencySymbol: "$", updatedAt: localStamp.addingTimeInterval(1)) == true)
        #expect(store.currencySymbol == "$")
        #expect(store.categories.map(\.name) == ["From phone"])
        #expect(store.incomeCategories.isEmpty)
        #expect(store.data.metaUpdatedAt == localStamp.addingTimeInterval(1))
    }

    // MARK: - Budgets

    @Test("Budgets can be set, updated, removed and are persisted")
    func budgetsCrud() {
        let url = Self.temporaryFileURL()
        let store = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        let foodID = store.categories[0].id
        let transportID = store.categories[1].id
        store.markMetaSynced()
        let before = store.data.metaUpdatedAt
        #expect(store.budgets.isEmpty)

        store.setBudget(categoryID: nil, limitMinor: 5_000_000)
        store.setBudget(categoryID: foodID, limitMinor: 1_500_000)
        #expect(store.budgets.count == 2)
        #expect(store.budget(for: nil)?.limitMinor == 5_000_000)
        #expect(store.budget(for: foodID)?.limitMinor == 1_500_000)
        #expect(store.budget(for: transportID) == nil)
        #expect(store.data.metaDirty == true)
        #expect(store.data.metaUpdatedAt > before)

        // Updating an existing limit does not duplicate it.
        store.setBudget(categoryID: foodID, limitMinor: 2_000_000)
        #expect(store.budgets.count == 2)
        #expect(store.budget(for: foodID)?.limitMinor == 2_000_000)

        // Zero / nil removes the limit.
        store.setBudget(categoryID: foodID, limitMinor: 0)
        #expect(store.budget(for: foodID) == nil)
        store.setBudget(categoryID: nil, limitMinor: nil)
        #expect(store.budgets.isEmpty)

        // Batch set: two limits in one call.
        store.setBudgets([
            (categoryID: nil, limitMinor: 6_000_000),
            (categoryID: transportID, limitMinor: 800_000),
            (categoryID: foodID, limitMinor: nil),
        ])
        #expect(store.budgets.count == 2)

        let reloaded = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        #expect(reloaded.budgets.count == 2)
        #expect(reloaded.budget(for: nil)?.limitMinor == 6_000_000)
        #expect(reloaded.budget(for: transportID)?.limitMinor == 800_000)
        #expect(reloaded.data == store.data)
    }

    @Test("Budget progress counts only live expenses of the same month")
    func budgetProgress() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26, 15))
        let foodID = store.categories[0].id
        let transportID = store.categories[1].id
        store.setBudget(categoryID: nil, limitMinor: 5_000_000)   // 50 000 ₽
        store.setBudget(categoryID: foodID, limitMinor: 1_500_000) // 15 000 ₽
        store.setBudget(categoryID: transportID, limitMinor: 8_000) // 80 ₽

        let food1 = store.add(amountMinor: 1_200_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 26, 10))!
        let food2 = store.add(amountMinor: 350_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 26, 11))!
        store.add(amountMinor: 100_000, categoryID: transportID, note: "", at: Self.date(2026, 12, 26, 12))
        store.addIncome(amountMinor: 9_000_000, sourceID: nil, note: "", at: Self.date(2026, 12, 26, 9))
        // Previous month and deleted entries must not count.
        store.add(amountMinor: 999_000, categoryID: foodID, note: "Ноябрь", at: Self.date(2026, 11, 30, 23, 59))
        let deleted = store.add(amountMinor: 500_000, categoryID: foodID, note: "Удалённая", at: Self.date(2026, 12, 26, 13))!
        store.delete(id: deleted.id)

        // Overall: 1 550 000 + 100 000 = 1 650 000 of 5 000 000.
        // Food: 1 550 000 of 1 500 000 -> over by 50 000.
        // Transport: 100 000 of 8 000 -> over.
        let progress = store.budgetProgress()
        #expect(progress.count == 3)
        #expect(progress[0].budget.categoryID == nil)
        #expect(progress[0].spentMinor == 1_650_000)
        #expect(progress[0].remainingMinor == 3_350_000)
        #expect(progress[0].isOver == false)
        #expect(progress[0].percent == 33)

        #expect(progress[1].budget.categoryID == foodID)
        #expect(progress[1].spentMinor == 1_550_000)
        #expect(progress[1].remainingMinor == -50_000)
        #expect(progress[1].isOver == true)
        #expect(progress[1].percent == 103)

        #expect(progress[2].budget.categoryID == transportID)
        #expect(progress[2].spentMinor == 100_000)
        #expect(progress[2].isOver == true)

        // Deleting one food expense brings it back under the limit.
        store.delete(id: food2.id)
        let afterDelete = store.budgetProgress()
        #expect(afterDelete[1].spentMinor == 1_200_000)
        #expect(afterDelete[1].remainingMinor == 300_000)
        #expect(afterDelete[1].isOver == false)
        #expect(afterDelete[1].percent == 80)

        // A month with no budgets yields no progress rows.
        let bare = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        #expect(bare.budgetProgress().isEmpty)
    }

    @Test("Deleting an expense category also removes its budget")
    func deleteCategoryRemovesBudget() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        let foodID = store.categories[0].id
        let transportID = store.categories[1].id
        store.markMetaSynced()
        store.setBudgets([
            (categoryID: nil, limitMinor: 5_000_000),
            (categoryID: foodID, limitMinor: 1_500_000),
            (categoryID: transportID, limitMinor: 800_000),
        ])
        store.markMetaSynced()
        let before = store.data.metaUpdatedAt

        store.deleteCategory(id: foodID)
        #expect(store.budget(for: foodID) == nil)
        #expect(store.budgets.count == 2)
        #expect(store.budget(for: nil)?.limitMinor == 5_000_000)
        #expect(store.budget(for: transportID)?.limitMinor == 800_000)
        #expect(store.data.metaDirty == true)
        #expect(store.data.metaUpdatedAt > before)
    }

    @Test("applyRemoteMeta replaces budgets together with the rest of meta")
    func applyRemoteBudgets() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26))
        let foodID = store.categories[0].id
        store.setBudget(categoryID: foodID, limitMinor: 100_000)
        let stamp = store.data.metaUpdatedAt

        #expect(store.applyRemoteMeta(categories: store.categories, incomeCategories: store.incomeCategories, budgets: [], currencySymbol: "₽", updatedAt: stamp.addingTimeInterval(-1)) == false)
        #expect(store.budgets.count == 1)

        let remoteBudgets = [Budget(categoryID: nil, limitMinor: 3_000_000), Budget(categoryID: foodID, limitMinor: 250_000)]
        #expect(store.applyRemoteMeta(categories: store.categories, incomeCategories: store.incomeCategories, budgets: remoteBudgets, currencySymbol: "₽", updatedAt: stamp.addingTimeInterval(1)) == true)
        #expect(store.budgets == remoteBudgets)
    }

    // MARK: - Analytics

    @Test("Breakdowns group live expenses by category and incomes by source")
    func analyticsBreakdowns() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26, 15))
        let foodID = store.categories[0].id
        let transportID = store.categories[1].id
        let salaryID = store.incomeCategories[0].id
        let freelanceID = store.incomeCategories[1].id

        store.add(amountMinor: 30_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 26, 10))
        store.add(amountMinor: 20_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 1, 0, 5))
        store.add(amountMinor: 10_000, categoryID: transportID, note: "", at: Self.date(2026, 12, 10, 12))
        store.add(amountMinor: 5_000, categoryID: nil, note: "", at: Self.date(2026, 12, 11, 12))
        let deleted = store.add(amountMinor: 99_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 12, 12))!
        store.delete(id: deleted.id)
        store.addIncome(amountMinor: 500_000, sourceID: salaryID, note: "", at: Self.date(2026, 12, 5, 10))
        store.addIncome(amountMinor: 200_000, sourceID: freelanceID, note: "", at: Self.date(2026, 12, 6, 10))
        store.addIncome(amountMinor: 50_000, sourceID: nil, note: "", at: Self.date(2026, 12, 7, 10))
        // Previous month.
        store.add(amountMinor: 50_000, categoryID: foodID, note: "", at: Self.date(2026, 11, 15, 12))

        let december = Self.date(2026, 12, 15)
        #expect(store.monthStart(containing: december) == Self.date(2026, 12, 1, 0))
        #expect(store.shiftMonth(Self.date(2026, 12, 1, 0), by: -1) == Self.date(2026, 11, 1, 0))
        #expect(store.shiftMonth(Self.date(2026, 12, 1, 0), by: 1) == Self.date(2027, 1, 1, 0))

        let totals = store.totals(inMonthOf: december)
        #expect(totals.expenseMinor == 65_000)
        #expect(totals.incomeMinor == 750_000)
        #expect(store.incomeMinor(inMonthOf: december) == 750_000)

        let expenses = store.expensesByCategory(inMonthOf: december)
        #expect(expenses.count == 3)
        #expect(expenses[0].categoryID == foodID)
        #expect(expenses[0].name == "Еда")
        #expect(expenses[0].emoji == "🍽️")
        #expect(expenses[0].amountMinor == 50_000)
        #expect(abs(expenses[0].share - 50_000.0 / 65_000.0) < 1e-9)
        #expect(expenses[1].categoryID == transportID)
        #expect(expenses[1].amountMinor == 10_000)
        #expect(expenses[2].categoryID == nil)
        #expect(expenses[2].name == "Без категории")
        #expect(expenses[2].amountMinor == 5_000)
        #expect(expenses.reduce(0) { $0 + $1.amountMinor } == 65_000)

        let incomes = store.incomeBySource(inMonthOf: december)
        #expect(incomes.count == 3)
        #expect(incomes.map(\.name) == ["Зарплата", "Фриланс", "Без источника"])
        #expect(incomes.map(\.amountMinor) == [500_000, 200_000, 50_000])
        #expect(abs(incomes[0].share - 500_000.0 / 750_000.0) < 1e-9)

        // Expenses of a deleted category fall into "Без категории" and merge with uncategorized ones.
        store.deleteCategory(id: transportID)
        let afterCategoryDelete = store.expensesByCategory(inMonthOf: december)
        #expect(afterCategoryDelete.count == 2)
        #expect(afterCategoryDelete[0].categoryID == foodID)
        #expect(afterCategoryDelete[1].categoryID == nil)
        #expect(afterCategoryDelete[1].amountMinor == 15_000)
        #expect(afterCategoryDelete[1].name == "Без категории")

        // An empty month yields empty breakdowns.
        #expect(store.expensesByCategory(inMonthOf: Self.date(2026, 10, 10)).isEmpty)
        #expect(store.incomeBySource(inMonthOf: Self.date(2026, 10, 10)).isEmpty)
    }

    @Test("Month summary compares expenses with the previous month")
    func analyticsMonthSummary() {
        let store = Self.makeStore(fileURL: Self.temporaryFileURL(), now: Self.date(2026, 12, 26, 15))
        let foodID = store.categories[0].id
        store.add(amountMinor: 65_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 10, 12))
        store.addIncome(amountMinor: 750_000, sourceID: nil, note: "", at: Self.date(2026, 12, 5, 12))
        store.add(amountMinor: 50_000, categoryID: foodID, note: "", at: Self.date(2026, 11, 15, 12))
        let deleted = store.add(amountMinor: 77_000, categoryID: foodID, note: "", at: Self.date(2026, 12, 12, 12))!
        store.delete(id: deleted.id)
        // September has expenses, October has none: October is -100% vs September.
        store.add(amountMinor: 30_000, categoryID: foodID, note: "", at: Self.date(2026, 9, 10, 12))

        let december = store.monthStart(containing: Self.date(2026, 12, 15))
        let summary = store.monthSummary(forMonthStart: december)
        #expect(summary.monthStart == Self.date(2026, 12, 1, 0))
        #expect(summary.expenseMinor == 65_000)
        #expect(summary.incomeMinor == 750_000)
        #expect(summary.netMinor == 685_000)
        #expect(summary.previousExpenseMinor == 50_000)
        #expect(summary.expenseChangeMinor == 15_000)
        #expect(abs((summary.expenseChangeFraction ?? 0) - 0.3) < 1e-9)

        // November: expenses exist, but October had none — nothing to compare with.
        let november = store.monthSummary(forMonthStart: store.shiftMonth(december, by: -1))
        #expect(november.expenseMinor == 50_000)
        #expect(november.previousExpenseMinor == 0)
        #expect(november.expenseChangeFraction == nil)

        // October: nothing spent, 30 000 in September -> -100%.
        let october = store.monthSummary(forMonthStart: Self.date(2026, 10, 1, 0))
        #expect(october.expenseMinor == 0)
        #expect(october.incomeMinor == 0)
        #expect(october.previousExpenseMinor == 30_000)
        #expect(october.expenseChangeMinor == -30_000)
        #expect(october.expenseChangeFraction == -1.0)
    }

    // MARK: - Compatibility

    @Test("v1 store file without incomes loads and migrates in memory")
    func migratesV1File() throws {
        let url = Self.temporaryFileURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let categoryID = UUID()
        let expenseID = UUID()
        let v1 = """
        {
          "version": 1,
          "currencySymbol": "₽",
          "categories": [{"id": "\(categoryID.uuidString)", "name": "Еда", "emoji": "🍽️"}],
          "expenses": [{"id": "\(expenseID.uuidString)", "amountMinor": 45000, "categoryID": "\(categoryID.uuidString)", "note": "Обед", "date": 780000000}]
        }
        """
        try Data(v1.utf8).write(to: url)

        let store = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        #expect(store.data.version == StoreData.currentVersion)
        #expect(store.expenses.count == 1)
        #expect(store.expenses[0].id == expenseID)
        #expect(store.expenses[0].amountMinor == 45_000)
        #expect(store.expenses[0].note == "Обед")
        #expect(store.categoryLabel(for: store.expenses[0]).name == "Еда")
        #expect(store.menuBarMode == .spending)
        #expect(store.incomes.isEmpty)
        #expect(store.incomeCategories.count == 4)
        #expect(store.currencySymbol == "₽")
        #expect(store.data.metaUpdatedAt == StoreData.defaultMetaUpdatedAt)
        // Entries and settings that predate sync support are queued for the first upload.
        #expect(store.data.dirtyEntryIDs == [expenseID])
        #expect(store.data.metaDirty == true)
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("corrupt").path))

        // The next mutation writes the migrated v3 file.
        store.addIncome(amountMinor: 10_000, sourceID: store.incomeCategories.first?.id, note: "Бонус")
        let reloaded = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        #expect(reloaded.expenses.count == 1)
        #expect(reloaded.incomes.count == 1)
        #expect(reloaded.data == store.data)
    }

    @Test("Explicitly emptied income sources stay empty after reload")
    func emptyIncomeSourcesPreserved() throws {
        let url = Self.temporaryFileURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let v2 = """
        {"version": 2, "currencySymbol": "$", "menuBarMode": "balance", "categories": [], "incomeCategories": [], "expenses": [], "incomes": []}
        """
        try Data(v2.utf8).write(to: url)

        let store = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        #expect(store.incomeCategories.isEmpty)
        #expect(store.categories.isEmpty)
        #expect(store.currencySymbol == "$")
        #expect(store.menuBarMode == .balance)
        #expect(store.menuBarTitle == "0 $")
    }

    @Test("Corrupt store file is preserved and replaced with defaults")
    func corruptFile() throws {
        let url = Self.temporaryFileURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)

        let store = Self.makeStore(fileURL: url, now: Self.date(2026, 12, 26))
        #expect(store.expenses.isEmpty)
        #expect(store.incomes.isEmpty)
        #expect(store.categories.count == 6)
        #expect(store.incomeCategories.count == 4)
        let backup = url.appendingPathExtension("corrupt")
        #expect(try String(contentsOf: backup, encoding: .utf8) == "not json")
    }
}
