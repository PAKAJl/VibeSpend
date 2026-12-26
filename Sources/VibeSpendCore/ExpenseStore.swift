import Foundation
import Observation

/// Single source of truth for the app: expenses, incomes, categories,
/// income sources, settings and their JSON persistence.
/// Main-actor isolated because it drives SwiftUI.
///
/// Deletions are tombstones (`deletedAt`): the entry stays in the file so
/// the sync server and other devices learn about the deletion. Public
/// getters (`expenses`, `incomes`, totals, history) only expose live entries.
@MainActor
@Observable
public final class ExpenseStore {
    public private(set) var data: StoreData
    public private(set) var lastError: String?

    public let fileURL: URL
    private let calendar: Calendar
    private let clock: () -> Date

    public init(
        fileURL: URL? = nil,
        calendar: Calendar = .current,
        clock: @escaping () -> Date = Date.init
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        self.calendar = calendar
        self.clock = clock

        if let loaded = Self.load(from: self.fileURL) {
            var migrated = loaded
            if migrated.version < StoreData.currentVersion {
                let wasPreSync = migrated.version < 3
                migrated.version = StoreData.currentVersion
                if wasPreSync {
                    // Entries and settings that existed before sync support must be
                    // uploaded on the first sync, otherwise the server would never learn about them.
                    migrated.dirtyEntryIDs = migrated.expenses.map(\.id) + migrated.incomes.map(\.id)
                    migrated.metaDirty = true
                }
            }
            self.data = migrated
        } else {
            self.data = .makeDefault()
        }
    }

    public static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("VibeSpend", isDirectory: true)
            .appendingPathComponent("store.json", isDirectory: false)
    }

    // MARK: - Read access

    public var currencySymbol: String { data.currencySymbol }
    public var menuBarMode: MenuBarMode { data.menuBarMode }
    public var categories: [Category] { data.categories }
    public var incomeCategories: [Category] { data.incomeCategories }
    public var budgets: [Budget] { data.budgets }

    /// Monthly limit for one expense category, or the overall limit when `categoryID == nil`.
    public func budget(for categoryID: UUID?) -> Budget? {
        data.budgets.first { $0.categoryID == categoryID }
    }

    /// Live expenses (tombstones hidden).
    public var expenses: [Expense] { data.expenses.filter { $0.deletedAt == nil } }
    /// Live incomes (tombstones hidden).
    public var incomes: [Income] { data.incomes.filter { $0.deletedAt == nil } }

    public func category(for id: UUID?) -> Category? {
        guard let id else { return nil }
        return data.categories.first { $0.id == id }
    }

    public func incomeSource(for id: UUID?) -> Category? {
        guard let id else { return nil }
        return data.incomeCategories.first { $0.id == id }
    }

    /// Emoji and title for an expense row; falls back when its category was deleted.
    public func categoryLabel(for expense: Expense) -> (emoji: String, name: String) {
        if let category = category(for: expense.categoryID) {
            return (category.emoji, category.name)
        }
        return ("❔", "Без категории")
    }

    /// Emoji and title for an income row; falls back when its source was deleted.
    public func sourceLabel(for income: Income) -> (emoji: String, name: String) {
        if let source = incomeSource(for: income.sourceID) {
            return (source.emoji, source.name)
        }
        return ("❔", "Без источника")
    }

    // MARK: - Totals

    public var todayTotalMinor: Int {
        let today = clock()
        return data.expenses
            .filter { $0.deletedAt == nil && calendar.isDate($0.date, inSameDayAs: today) }
            .reduce(0) { $0 + $1.amountMinor }
    }

    public var monthTotalMinor: Int {
        let now = clock()
        return data.expenses
            .filter { $0.deletedAt == nil && calendar.isDate($0.date, equalTo: now, toGranularity: .month) }
            .reduce(0) { $0 + $1.amountMinor }
    }

    public var todayIncomeMinor: Int {
        let today = clock()
        return data.incomes
            .filter { $0.deletedAt == nil && calendar.isDate($0.date, inSameDayAs: today) }
            .reduce(0) { $0 + $1.amountMinor }
    }

    public var monthIncomeMinor: Int {
        let now = clock()
        return data.incomes
            .filter { $0.deletedAt == nil && calendar.isDate($0.date, equalTo: now, toGranularity: .month) }
            .reduce(0) { $0 + $1.amountMinor }
    }

    /// Today's income minus today's expenses.
    public var todayBalanceMinor: Int { todayIncomeMinor - todayTotalMinor }

    /// This month's income minus this month's expenses.
    public var monthBalanceMinor: Int { monthIncomeMinor - monthTotalMinor }

    /// Text shown in the menu bar, e.g. `−1 240 ₽`, `+500 ₽` or `0 ₽`,
    /// depending on `menuBarMode`.
    public var menuBarTitle: String {
        switch data.menuBarMode {
        case .spending:
            return AmountFormatter.string(minor: todayTotalMinor, symbol: currencySymbol, showMinus: true)
        case .balance:
            return AmountFormatter.string(minor: todayBalanceMinor, symbol: currencySymbol, showPlus: true)
        }
    }

    /// Signed amount for balances: `+500 ₽`, `−1 240 ₽`, `0 ₽`.
    public func signedString(minor: Int) -> String {
        AmountFormatter.string(minor: minor, symbol: currencySymbol, showPlus: true)
    }

    // MARK: - Budgets

    /// Live spending in the month containing `date`, for one expense category
    /// or for all expenses when `categoryID == nil`.
    public func spentMinor(categoryID: UUID?, inMonthOf date: Date) -> Int {
        data.expenses
            .filter { expense in
                expense.deletedAt == nil
                    && calendar.isDate(expense.date, equalTo: date, toGranularity: .month)
                    && (categoryID == nil || expense.categoryID == categoryID)
            }
            .reduce(0) { $0 + $1.amountMinor }
    }

    /// Budgets with progress for the month containing `date` (defaults to now):
    /// the overall budget first (if set), then categories in their list order.
    public func budgetProgress(inMonthOf date: Date? = nil) -> [BudgetProgress] {
        let monthDate = date ?? clock()
        var result: [BudgetProgress] = []
        if let overall = budget(for: nil) {
            result.append(BudgetProgress(budget: overall, spentMinor: spentMinor(categoryID: nil, inMonthOf: monthDate)))
        }
        for category in data.categories {
            if let categoryBudget = budget(for: category.id) {
                result.append(BudgetProgress(budget: categoryBudget, spentMinor: spentMinor(categoryID: category.id, inMonthOf: monthDate)))
            }
        }
        return result
    }

    /// Adds, updates or removes (`limitMinor == nil` or `<= 0`) a monthly limit.
    public func setBudget(categoryID: UUID?, limitMinor: Int?) {
        setBudgets([(categoryID: categoryID, limitMinor: limitMinor)])
    }

    /// Applies several limit changes at once (one meta stamp bump, one save).
    public func setBudgets(_ limits: [(categoryID: UUID?, limitMinor: Int?)]) {
        var changed = false
        for item in limits {
            let index = data.budgets.firstIndex { $0.categoryID == item.categoryID }
            if let limit = item.limitMinor, limit > 0 {
                if let index {
                    if data.budgets[index].limitMinor != limit {
                        data.budgets[index].limitMinor = limit
                        changed = true
                    }
                } else {
                    data.budgets.append(Budget(categoryID: item.categoryID, limitMinor: limit))
                    changed = true
                }
            } else if let index {
                data.budgets.remove(at: index)
                changed = true
            }
        }
        if changed {
            touchMeta()
            save()
        }
    }

    /// Today's expenses, newest first.
    public func todayExpenses() -> [Expense] {
        let today = clock()
        return data.expenses
            .filter { $0.deletedAt == nil && calendar.isDate($0.date, inSameDayAs: today) }
            .sorted { $0.date > $1.date }
    }

    /// Today's incomes, newest first.
    public func todayIncomes() -> [Income] {
        let today = clock()
        return data.incomes
            .filter { $0.deletedAt == nil && calendar.isDate($0.date, inSameDayAs: today) }
            .sorted { $0.date > $1.date }
    }

    // MARK: - Analytics

    /// Start of the month (first day, 00:00) containing `date`.
    public func monthStart(containing date: Date) -> Date {
        let components = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: components) ?? calendar.startOfDay(for: date)
    }

    /// Shifts a month start by `delta` months (negative = backwards).
    public func shiftMonth(_ monthStart: Date, by delta: Int) -> Date {
        calendar.date(byAdding: .month, value: delta, to: monthStart) ?? monthStart
    }

    /// Live income in the month containing `date`.
    public func incomeMinor(inMonthOf date: Date) -> Int {
        data.incomes
            .filter { $0.deletedAt == nil && calendar.isDate($0.date, equalTo: date, toGranularity: .month) }
            .reduce(0) { $0 + $1.amountMinor }
    }

    /// Live expenses and incomes of the month containing `date`.
    public func totals(inMonthOf date: Date) -> (expenseMinor: Int, incomeMinor: Int) {
        (spentMinor(categoryID: nil, inMonthOf: date), incomeMinor(inMonthOf: date))
    }

    /// Live expenses in the month containing `date` grouped by category, largest
    /// first. Entries without a category (or with a deleted one) are merged into
    /// a single "Без категории" slice.
    public func expensesByCategory(inMonthOf date: Date) -> [CategorySlice] {
        let monthExpenses = data.expenses.filter {
            $0.deletedAt == nil && calendar.isDate($0.date, equalTo: date, toGranularity: .month)
        }
        var totals: [UUID?: Int] = [:]
        for expense in monthExpenses {
            let key: UUID? = category(for: expense.categoryID) != nil ? expense.categoryID : nil
            totals[key, default: 0] += expense.amountMinor
        }
        return Self.slices(totals: totals) { [self] id in
            guard let id, let category = category(for: id) else { return ("❔", "Без категории") }
            return (category.emoji, category.name)
        }
    }

    /// Live incomes in the month containing `date` grouped by source, largest
    /// first. Incomes without a source (or with a deleted one) are merged into
    /// a single "Без источника" slice.
    public func incomeBySource(inMonthOf date: Date) -> [CategorySlice] {
        let monthIncomes = data.incomes.filter {
            $0.deletedAt == nil && calendar.isDate($0.date, equalTo: date, toGranularity: .month)
        }
        var totals: [UUID?: Int] = [:]
        for income in monthIncomes {
            let key: UUID? = incomeSource(for: income.sourceID) != nil ? income.sourceID : nil
            totals[key, default: 0] += income.amountMinor
        }
        return Self.slices(totals: totals) { [self] id in
            guard let id, let source = incomeSource(for: id) else { return ("❔", "Без источника") }
            return (source.emoji, source.name)
        }
    }

    /// Totals for the month starting at `monthStart` plus the previous month's
    /// expenses for a month-over-month comparison.
    public func monthSummary(forMonthStart monthStart: Date) -> MonthSummary {
        let monthTotals = totals(inMonthOf: monthStart)
        let previousMonth = shiftMonth(monthStart, by: -1)
        return MonthSummary(
            monthStart: monthStart,
            expenseMinor: monthTotals.expenseMinor,
            incomeMinor: monthTotals.incomeMinor,
            previousExpenseMinor: spentMinor(categoryID: nil, inMonthOf: previousMonth)
        )
    }

    private static func slices(
        totals: [UUID?: Int],
        resolve: (UUID?) -> (emoji: String, name: String)
    ) -> [CategorySlice] {
        let grandTotal = totals.values.reduce(0, +)
        guard grandTotal > 0 else { return [] }
        return totals.map { key, amount -> CategorySlice in
            let label = resolve(key)
            return CategorySlice(
                categoryID: key,
                name: label.name,
                emoji: label.emoji,
                amountMinor: amount,
                share: Double(amount) / Double(grandTotal)
            )
        }
        .sorted { lhs, rhs in
            if lhs.amountMinor != rhs.amountMinor { return lhs.amountMinor > rhs.amountMinor }
            return lhs.name < rhs.name
        }
    }

    // MARK: - History

    public func item(for expense: Expense) -> HistoryItem {
        let label = categoryLabel(for: expense)
        return HistoryItem(
            id: expense.id,
            kind: .expense,
            amountMinor: expense.amountMinor,
            categoryID: expense.categoryID,
            emoji: label.emoji,
            title: label.name,
            note: expense.note,
            date: expense.date
        )
    }

    public func item(for income: Income) -> HistoryItem {
        let label = sourceLabel(for: income)
        return HistoryItem(
            id: income.id,
            kind: .income,
            amountMinor: income.amountMinor,
            categoryID: income.sourceID,
            emoji: label.emoji,
            title: label.name,
            note: income.note,
            date: income.date
        )
    }

    /// Live expenses and incomes grouped by month (newest month first) and by day
    /// (newest day first), each group carrying expense, income and net totals.
    public func history() -> [MonthGroup] {
        let items = data.expenses.filter { $0.deletedAt == nil }.map { item(for: $0) }
            + data.incomes.filter { $0.deletedAt == nil }.map { item(for: $0) }

        var byMonth: [Date: [HistoryItem]] = [:]
        for item in items {
            let components = calendar.dateComponents([.year, .month], from: item.date)
            guard let monthStart = calendar.date(from: components) else { continue }
            byMonth[monthStart, default: []].append(item)
        }

        return byMonth.keys.sorted(by: >).map { monthStart in
            let monthItems = byMonth[monthStart] ?? []

            var byDay: [Date: [HistoryItem]] = [:]
            for item in monthItems {
                byDay[calendar.startOfDay(for: item.date), default: []].append(item)
            }

            let dayGroups = byDay.keys.sorted(by: >).map { day -> DayGroup in
                let dayItems = (byDay[day] ?? []).sorted { $0.date > $1.date }
                return DayGroup(
                    day: day,
                    expenseMinor: dayItems.filter { $0.kind == .expense }.reduce(0) { $0 + $1.amountMinor },
                    incomeMinor: dayItems.filter { $0.kind == .income }.reduce(0) { $0 + $1.amountMinor },
                    items: dayItems
                )
            }

            return MonthGroup(
                monthStart: monthStart,
                expenseMinor: monthItems.filter { $0.kind == .expense }.reduce(0) { $0 + $1.amountMinor },
                incomeMinor: monthItems.filter { $0.kind == .income }.reduce(0) { $0 + $1.amountMinor },
                days: dayGroups
            )
        }
    }

    // MARK: - Mutations

    private func markDirty(_ id: UUID) {
        if !data.dirtyEntryIDs.contains(id) {
            data.dirtyEntryIDs.append(id)
        }
    }

    private func touchMeta() {
        let now = clock()
        data.metaUpdatedAt = now > data.metaUpdatedAt ? now : data.metaUpdatedAt.addingTimeInterval(0.001)
        data.metaDirty = true
    }

    @discardableResult
    public func add(amountMinor: Int, categoryID: UUID?, note: String, at date: Date? = nil) -> Expense? {
        guard amountMinor > 0 else { return nil }
        let now = clock()
        let expense = Expense(
            amountMinor: amountMinor,
            categoryID: categoryID,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            date: date ?? now,
            updatedAt: now,
            deletedAt: nil
        )
        data.expenses.append(expense)
        markDirty(expense.id)
        save()
        return expense
    }

    /// Edits a live expense in place. The date is kept; `updatedAt` gets a
    /// strictly newer stamp and the entry is queued for sync.
    @discardableResult
    public func updateExpense(id: UUID, amountMinor: Int, categoryID: UUID?, note: String) -> Bool {
        guard amountMinor > 0,
              let index = data.expenses.firstIndex(where: { $0.id == id }),
              data.expenses[index].deletedAt == nil
        else { return false }
        let now = clock()
        let stamp = now > data.expenses[index].updatedAt ? now : data.expenses[index].updatedAt.addingTimeInterval(0.001)
        data.expenses[index].amountMinor = amountMinor
        data.expenses[index].categoryID = categoryID
        data.expenses[index].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        data.expenses[index].updatedAt = stamp
        markDirty(id)
        save()
        return true
    }

    /// Edits a live income in place. The date is kept; `updatedAt` gets a
    /// strictly newer stamp and the entry is queued for sync.
    @discardableResult
    public func updateIncome(id: UUID, amountMinor: Int, sourceID: UUID?, note: String) -> Bool {
        guard amountMinor > 0,
              let index = data.incomes.firstIndex(where: { $0.id == id }),
              data.incomes[index].deletedAt == nil
        else { return false }
        let now = clock()
        let stamp = now > data.incomes[index].updatedAt ? now : data.incomes[index].updatedAt.addingTimeInterval(0.001)
        data.incomes[index].amountMinor = amountMinor
        data.incomes[index].sourceID = sourceID
        data.incomes[index].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        data.incomes[index].updatedAt = stamp
        markDirty(id)
        save()
        return true
    }

    /// Marks the expense as deleted (tombstone) with a strictly newer stamp.
    public func delete(id: UUID) {
        guard let index = data.expenses.firstIndex(where: { $0.id == id }),
              data.expenses[index].deletedAt == nil
        else { return }
        let now = clock()
        let stamp = now > data.expenses[index].updatedAt ? now : data.expenses[index].updatedAt.addingTimeInterval(0.001)
        data.expenses[index].deletedAt = stamp
        data.expenses[index].updatedAt = stamp
        markDirty(id)
        save()
    }

    @discardableResult
    public func addIncome(amountMinor: Int, sourceID: UUID?, note: String, at date: Date? = nil) -> Income? {
        guard amountMinor > 0 else { return nil }
        let now = clock()
        let income = Income(
            amountMinor: amountMinor,
            sourceID: sourceID,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            date: date ?? now,
            updatedAt: now,
            deletedAt: nil
        )
        data.incomes.append(income)
        markDirty(income.id)
        save()
        return income
    }

    /// Marks the income as deleted (tombstone) with a strictly newer stamp.
    public func deleteIncome(id: UUID) {
        guard let index = data.incomes.firstIndex(where: { $0.id == id }),
              data.incomes[index].deletedAt == nil
        else { return }
        let now = clock()
        let stamp = now > data.incomes[index].updatedAt ? now : data.incomes[index].updatedAt.addingTimeInterval(0.001)
        data.incomes[index].deletedAt = stamp
        data.incomes[index].updatedAt = stamp
        markDirty(id)
        save()
    }

    @discardableResult
    public func addCategory(name: String, emoji: String) -> Category? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let trimmedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        let category = Category(name: trimmedName, emoji: trimmedEmoji.first.map(String.init) ?? "🏷️")
        data.categories.append(category)
        touchMeta()
        save()
        return category
    }

    /// Removes the category and its monthly budget; existing expenses keep
    /// their `categoryID` and are shown as "Без категории".
    public func deleteCategory(id: UUID) {
        let countBefore = data.categories.count
        data.categories.removeAll { $0.id == id }
        if data.categories.count != countBefore {
            data.budgets.removeAll { $0.categoryID == id }
            touchMeta()
            save()
        }
    }

    @discardableResult
    public func addIncomeSource(name: String, emoji: String) -> Category? {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return nil }
        let trimmedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = Category(name: trimmedName, emoji: trimmedEmoji.first.map(String.init) ?? "🏷️")
        data.incomeCategories.append(source)
        touchMeta()
        save()
        return source
    }

    /// Removes the income source only; existing incomes are shown as "Без источника".
    public func deleteIncomeSource(id: UUID) {
        let countBefore = data.incomeCategories.count
        data.incomeCategories.removeAll { $0.id == id }
        if data.incomeCategories.count != countBefore {
            touchMeta()
            save()
        }
    }

    public func setCurrencySymbol(_ symbol: String) {
        let trimmed = String(symbol.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4))
        guard !trimmed.isEmpty, trimmed != data.currencySymbol else { return }
        data.currencySymbol = trimmed
        touchMeta()
        save()
    }

    public func setMenuBarMode(_ mode: MenuBarMode) {
        guard mode != data.menuBarMode else { return }
        data.menuBarMode = mode
        save()
    }

    // MARK: - Sync support

    /// Applies entries received from the server. Last-write-wins per entry:
    /// a remote copy replaces the local one only when it is strictly newer.
    @discardableResult
    public func applyRemote(_ incoming: [RemoteEntry]) -> Bool {
        var changed = false
        for remote in incoming {
            let localUpdated: Date? = data.expenses.first(where: { $0.id == remote.id })?.updatedAt
                ?? data.incomes.first(where: { $0.id == remote.id })?.updatedAt
            if let localUpdated, localUpdated >= remote.updatedAt { continue }

            data.expenses.removeAll { $0.id == remote.id }
            data.incomes.removeAll { $0.id == remote.id }
            switch remote.kind {
            case .expense:
                data.expenses.append(Expense(
                    id: remote.id,
                    amountMinor: remote.amountMinor,
                    categoryID: remote.categoryID,
                    note: remote.note,
                    date: remote.date,
                    updatedAt: remote.updatedAt,
                    deletedAt: remote.deletedAt
                ))
            case .income:
                data.incomes.append(Income(
                    id: remote.id,
                    amountMinor: remote.amountMinor,
                    sourceID: remote.categoryID,
                    note: remote.note,
                    date: remote.date,
                    updatedAt: remote.updatedAt,
                    deletedAt: remote.deletedAt
                ))
            }
            data.dirtyEntryIDs.removeAll { $0 == remote.id }
            changed = true
        }
        if changed { save() }
        return changed
    }

    /// Replaces categories, income sources, budgets and currency when the server
    /// copy is at least as new (ties go to the server, which keeps devices converged).
    @discardableResult
    public func applyRemoteMeta(
        categories: [Category],
        incomeCategories: [Category],
        budgets: [Budget] = [],
        currencySymbol: String,
        updatedAt: Date
    ) -> Bool {
        guard updatedAt >= data.metaUpdatedAt else { return false }
        let trimmedSymbol = String(currencySymbol.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4))
        data.categories = categories
        data.incomeCategories = incomeCategories
        data.budgets = budgets
        if !trimmedSymbol.isEmpty {
            data.currencySymbol = trimmedSymbol
        }
        data.metaUpdatedAt = updatedAt
        save()
        return true
    }

    /// Marks the given entries as pending upload (used when sync points at a new server).
    public func markAllDirty(_ ids: [UUID]) {
        var changed = false
        for id in ids where !data.dirtyEntryIDs.contains(id) {
            data.dirtyEntryIDs.append(id)
            changed = true
        }
        if changed { save() }
    }

    /// Clears the "settings changed locally" flag after a successful sync.
    public func markMetaSynced() {
        guard data.metaDirty else { return }
        data.metaDirty = false
        save()
    }

    /// Clears the dirty flag for entries the server has accepted, unless the
    /// entry was edited locally again while the request was in flight.
    public func markEntriesSynced(_ synced: [(id: UUID, updatedAt: Date)]) {
        var changed = false
        for item in synced {
            let currentUpdated: Date? = data.expenses.first(where: { $0.id == item.id })?.updatedAt
                ?? data.incomes.first(where: { $0.id == item.id })?.updatedAt
            if let currentUpdated, currentUpdated > item.updatedAt { continue }
            let before = data.dirtyEntryIDs.count
            data.dirtyEntryIDs.removeAll { $0 == item.id }
            if data.dirtyEntryIDs.count != before { changed = true }
        }
        if changed { save() }
    }

    // MARK: - Persistence

    private static func load(from url: URL) -> StoreData? {
        guard let raw = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode(StoreData.self, from: raw) {
            return decoded
        }
        // Keep a copy of an unreadable file instead of silently losing it.
        let backup = url.appendingPathExtension("corrupt")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.copyItem(at: url, to: backup)
        return nil
    }

    public func save() {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let raw = try encoder.encode(data)
            try raw.write(to: fileURL, options: .atomic)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }
}
