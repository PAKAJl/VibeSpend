import Foundation

/// A spending category or an income source shown as a chip in the quick-add panel.
public struct Category: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var emoji: String

    public init(id: UUID = UUID(), name: String, emoji: String) {
        self.id = id
        self.name = name
        self.emoji = emoji
    }
}

/// A single expense. The amount is stored in minor units (kopecks/cents)
/// so all arithmetic stays exact integer math.
///
/// `updatedAt` / `deletedAt` drive sync: a deletion only marks the entry
/// (tombstone) so other devices learn about it; `updatedAt` is the
/// last-write-wins stamp. Files written before v3 have neither field and
/// decode with `updatedAt = date`, `deletedAt = nil`.
public struct Expense: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var amountMinor: Int
    public var categoryID: UUID?
    public var note: String
    public var date: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        amountMinor: Int,
        categoryID: UUID?,
        note: String = "",
        date: Date = Date(),
        updatedAt: Date? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.amountMinor = amountMinor
        self.categoryID = categoryID
        self.note = note
        self.date = date
        self.updatedAt = updatedAt ?? date
        self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, amountMinor, categoryID, note, date, updatedAt, deletedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        amountMinor = try container.decode(Int.self, forKey: .amountMinor)
        categoryID = try container.decodeIfPresent(UUID.self, forKey: .categoryID)
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        date = try container.decode(Date.self, forKey: .date)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? date
        deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
    }
}

/// A single income entry. Same money and sync rules as `Expense`;
/// `sourceID` points into `StoreData.incomeCategories`.
public struct Income: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var amountMinor: Int
    public var sourceID: UUID?
    public var note: String
    public var date: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        amountMinor: Int,
        sourceID: UUID?,
        note: String = "",
        date: Date = Date(),
        updatedAt: Date? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.amountMinor = amountMinor
        self.sourceID = sourceID
        self.note = note
        self.date = date
        self.updatedAt = updatedAt ?? date
        self.deletedAt = deletedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, amountMinor, sourceID, note, date, updatedAt, deletedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        amountMinor = try container.decode(Int.self, forKey: .amountMinor)
        sourceID = try container.decodeIfPresent(UUID.self, forKey: .sourceID)
        note = try container.decodeIfPresent(String.self, forKey: .note) ?? ""
        date = try container.decode(Date.self, forKey: .date)
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? date
        deletedAt = try container.decodeIfPresent(Date.self, forKey: .deletedAt)
    }
}

/// What the menu bar title shows: today's spending or today's net balance.
public enum MenuBarMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case spending
    case balance

    public var id: String { rawValue }
}

/// A monthly spending limit. `categoryID == nil` is the overall limit for all
/// expenses; otherwise the limit applies to one expense category.
public struct Budget: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var categoryID: UUID?
    public var limitMinor: Int

    /// Stable identity for lists: `"overall"` or the category UUID string.
    public var id: String { categoryID?.uuidString ?? "overall" }

    public init(categoryID: UUID?, limitMinor: Int) {
        self.categoryID = categoryID
        self.limitMinor = limitMinor
    }
}

/// A budget together with the current month's spending against it.
public struct BudgetProgress: Equatable, Sendable {
    public let budget: Budget
    public let spentMinor: Int

    public init(budget: Budget, spentMinor: Int) {
        self.budget = budget
        self.spentMinor = spentMinor
    }

    public var remainingMinor: Int { budget.limitMinor - spentMinor }
    public var isOver: Bool { spentMinor > budget.limitMinor }
    public var fraction: Double { budget.limitMinor > 0 ? Double(spentMinor) / Double(budget.limitMinor) : 0 }
    public var percent: Int { Int((fraction * 100).rounded()) }
}

/// One slice of an analytics breakdown: a category (or income source) with its total.
public struct CategorySlice: Identifiable, Equatable, Sendable {
    public let categoryID: UUID?
    public let name: String
    public let emoji: String
    public let amountMinor: Int
    /// Share of the breakdown total, 0...1.
    public let share: Double

    /// `"none"` for entries without a category/source, otherwise the UUID string.
    public var id: String { categoryID?.uuidString ?? "none" }

    public init(categoryID: UUID?, name: String, emoji: String, amountMinor: Int, share: Double) {
        self.categoryID = categoryID
        self.name = name
        self.emoji = emoji
        self.amountMinor = amountMinor
        self.share = share
    }
}

/// Totals of one month and the previous month's expenses for comparison.
public struct MonthSummary: Equatable, Sendable {
    public let monthStart: Date
    public let expenseMinor: Int
    public let incomeMinor: Int
    public let previousExpenseMinor: Int

    public init(monthStart: Date, expenseMinor: Int, incomeMinor: Int, previousExpenseMinor: Int) {
        self.monthStart = monthStart
        self.expenseMinor = expenseMinor
        self.incomeMinor = incomeMinor
        self.previousExpenseMinor = previousExpenseMinor
    }

    public var netMinor: Int { incomeMinor - expenseMinor }
    public var expenseChangeMinor: Int { expenseMinor - previousExpenseMinor }

    /// Relative change of expenses vs the previous month; nil when the previous
    /// month had no expenses (nothing to compare with).
    public var expenseChangeFraction: Double? {
        guard previousExpenseMinor > 0 else { return nil }
        return Double(expenseMinor - previousExpenseMinor) / Double(previousExpenseMinor)
    }
}

/// Everything persisted to disk in one JSON file.
public struct StoreData: Codable, Equatable, Sendable {
    public static let currentVersion = 4
    public static let defaultMetaUpdatedAt = Date(timeIntervalSince1970: 0)

    public var version: Int
    public var currencySymbol: String
    public var menuBarMode: MenuBarMode
    /// Stamp of the last local change to categories / income sources / currency / budgets.
    public var metaUpdatedAt: Date
    /// True when local categories / sources / currency / budgets changed and must be pushed.
    /// A device that never edited them only receives the server copy.
    public var metaDirty: Bool
    public var categories: [Category]
    public var incomeCategories: [Category]
    public var budgets: [Budget]
    public var expenses: [Expense]
    public var incomes: [Income]
    /// Entries created, edited or deleted locally and not yet accepted by the server.
    public var dirtyEntryIDs: [UUID]

    public init(
        version: Int = StoreData.currentVersion,
        currencySymbol: String = "₽",
        menuBarMode: MenuBarMode = .spending,
        metaUpdatedAt: Date = StoreData.defaultMetaUpdatedAt,
        metaDirty: Bool = false,
        categories: [Category] = [],
        incomeCategories: [Category] = [],
        budgets: [Budget] = [],
        expenses: [Expense] = [],
        incomes: [Income] = [],
        dirtyEntryIDs: [UUID] = []
    ) {
        self.version = version
        self.currencySymbol = currencySymbol
        self.menuBarMode = menuBarMode
        self.metaUpdatedAt = metaUpdatedAt
        self.metaDirty = metaDirty
        self.categories = categories
        self.incomeCategories = incomeCategories
        self.budgets = budgets
        self.expenses = expenses
        self.incomes = incomes
        self.dirtyEntryIDs = dirtyEntryIDs
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case currencySymbol
        case menuBarMode
        case metaUpdatedAt
        case metaDirty
        case categories
        case incomeCategories
        case budgets
        case expenses
        case incomes
        case dirtyEntryIDs
    }

    /// Tolerant decoding: files written by v1/v2 (no incomes, income sources,
    /// menu bar mode or sync fields) still load instead of being treated as corrupt.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        currencySymbol = try container.decodeIfPresent(String.self, forKey: .currencySymbol) ?? "₽"
        menuBarMode = try container.decodeIfPresent(MenuBarMode.self, forKey: .menuBarMode) ?? .spending
        metaUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .metaUpdatedAt) ?? StoreData.defaultMetaUpdatedAt
        metaDirty = try container.decodeIfPresent(Bool.self, forKey: .metaDirty) ?? false
        categories = try container.decodeIfPresent([Category].self, forKey: .categories) ?? []
        incomeCategories = try container.decodeIfPresent([Category].self, forKey: .incomeCategories)
            ?? StoreData.defaultIncomeCategories
        budgets = try container.decodeIfPresent([Budget].self, forKey: .budgets) ?? []
        expenses = try container.decodeIfPresent([Expense].self, forKey: .expenses) ?? []
        incomes = try container.decodeIfPresent([Income].self, forKey: .incomes) ?? []
        dirtyEntryIDs = try container.decodeIfPresent([UUID].self, forKey: .dirtyEntryIDs) ?? []
    }

    /// Default category / source ids are deterministic: every fresh device gets
    /// the same ids, so two devices adopting each other's default meta can never
    /// orphan entries that reference them.
    public static let defaultExpenseCategories: [Category] = [
        Category(id: UUID(uuidString: "A1000000-0000-4000-8000-000000000001")!, name: "Еда", emoji: "🍽️"),
        Category(id: UUID(uuidString: "A1000000-0000-4000-8000-000000000002")!, name: "Транспорт", emoji: "🚇"),
        Category(id: UUID(uuidString: "A1000000-0000-4000-8000-000000000003")!, name: "Дом", emoji: "🏠"),
        Category(id: UUID(uuidString: "A1000000-0000-4000-8000-000000000004")!, name: "Развлечения", emoji: "🎮"),
        Category(id: UUID(uuidString: "A1000000-0000-4000-8000-000000000005")!, name: "Здоровье", emoji: "💊"),
        Category(id: UUID(uuidString: "A1000000-0000-4000-8000-000000000006")!, name: "Прочее", emoji: "📦"),
    ]

    public static let defaultIncomeCategories: [Category] = [
        Category(id: UUID(uuidString: "A2000000-0000-4000-8000-000000000001")!, name: "Зарплата", emoji: "💼"),
        Category(id: UUID(uuidString: "A2000000-0000-4000-8000-000000000002")!, name: "Фриланс", emoji: "💻"),
        Category(id: UUID(uuidString: "A2000000-0000-4000-8000-000000000003")!, name: "Подарки", emoji: "🎁"),
        Category(id: UUID(uuidString: "A2000000-0000-4000-8000-000000000004")!, name: "Прочее", emoji: "📦"),
    ]

    public static func makeDefault() -> StoreData {
        StoreData(
            currencySymbol: "₽",
            menuBarMode: .spending,
            metaUpdatedAt: defaultMetaUpdatedAt,
            // Seeded with epoch 0 so a fresh install uploads defaults only into an
            // empty server; any real server copy is at least as new and wins ties.
            metaDirty: true,
            categories: defaultExpenseCategories,
            incomeCategories: defaultIncomeCategories,
            budgets: [],
            expenses: [],
            incomes: [],
            dirtyEntryIDs: []
        )
    }
}

public enum EntryKind: String, Codable, Sendable {
    case expense
    case income
}

/// A transaction as it arrives from the sync server.
public struct RemoteEntry: Equatable, Sendable {
    public var id: UUID
    public var kind: EntryKind
    public var amountMinor: Int
    /// Expense category id for expenses, income source id for incomes.
    public var categoryID: UUID?
    public var note: String
    public var date: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: UUID,
        kind: EntryKind,
        amountMinor: Int,
        categoryID: UUID?,
        note: String,
        date: Date,
        updatedAt: Date,
        deletedAt: Date?
    ) {
        self.id = id
        self.kind = kind
        self.amountMinor = amountMinor
        self.categoryID = categoryID
        self.note = note
        self.date = date
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

/// A unified row for the history view: an expense or an income with its
/// display labels already resolved.
public struct HistoryItem: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: EntryKind
    public let amountMinor: Int
    /// Expense category id or income source id, used to prefill the edit form.
    public let categoryID: UUID?
    public let emoji: String
    public let title: String
    public let note: String
    public let date: Date

    public init(
        id: UUID,
        kind: EntryKind,
        amountMinor: Int,
        categoryID: UUID?,
        emoji: String,
        title: String,
        note: String,
        date: Date
    ) {
        self.id = id
        self.kind = kind
        self.amountMinor = amountMinor
        self.categoryID = categoryID
        self.emoji = emoji
        self.title = title
        self.note = note
        self.date = date
    }
}

/// One day in the history view, merging expenses and incomes.
public struct DayGroup: Identifiable, Equatable, Sendable {
    public var id: Date { day }
    public var day: Date
    public var expenseMinor: Int
    public var incomeMinor: Int
    public var items: [HistoryItem]

    /// Income minus expenses for the day.
    public var netMinor: Int { incomeMinor - expenseMinor }

    public init(day: Date, expenseMinor: Int, incomeMinor: Int, items: [HistoryItem]) {
        self.day = day
        self.expenseMinor = expenseMinor
        self.incomeMinor = incomeMinor
        self.items = items
    }
}

/// One month in the history view, merging expenses and incomes.
public struct MonthGroup: Identifiable, Equatable, Sendable {
    public var id: Date { monthStart }
    public var monthStart: Date
    public var expenseMinor: Int
    public var incomeMinor: Int
    public var days: [DayGroup]

    /// Income minus expenses for the month.
    public var netMinor: Int { incomeMinor - expenseMinor }

    public init(monthStart: Date, expenseMinor: Int, incomeMinor: Int, days: [DayGroup]) {
        self.monthStart = monthStart
        self.expenseMinor = expenseMinor
        self.incomeMinor = incomeMinor
        self.days = days
    }
}
