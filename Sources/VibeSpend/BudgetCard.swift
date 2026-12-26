import SwiftUI
import VibeSpendCore

/// Progress card for current-month budgets: overall limit first, then categories.
struct BudgetCard: View {
    let store: ExpenseStore
    var progress: [BudgetProgress]?

    var body: some View {
        let items = progress ?? store.budgetProgress()
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Text("Бюджет на месяц")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                ForEach(items, id: \.budget.id) { item in
                    BudgetRowView(store: store, progress: item)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
        }
    }
}

/// One budget line: title, spent/limit, progress bar, remaining (or overspend) and percent.
struct BudgetRowView: View {
    let store: ExpenseStore
    let progress: BudgetProgress

    var body: some View {
        let label = self.label
        let barColor = self.color
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(label.emoji)
                    .font(.system(size: 12))
                Text(label.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text("\(AmountFormatter.string(minor: progress.spentMinor, symbol: store.currencySymbol)) / \(AmountFormatter.string(minor: progress.budget.limitMinor, symbol: store.currencySymbol))")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(progress.isOver ? Color.red : Color.secondary)
                    .lineLimit(1)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: geometry.size.width * min(max(progress.fraction, 0), 1))
                }
            }
            .frame(height: 5)
            HStack(spacing: 4) {
                Text(progress.isOver
                     ? "Перерасход \(AmountFormatter.string(minor: -progress.remainingMinor, symbol: store.currencySymbol))"
                     : "Осталось \(AmountFormatter.string(minor: progress.remainingMinor, symbol: store.currencySymbol))")
                    .font(.system(size: 10))
                    .foregroundStyle(progress.isOver ? Color.red : Color.secondary)
                    .monospacedDigit()
                Spacer(minLength: 2)
                Text("\(progress.percent)%")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(progress.isOver ? Color.red : (progress.fraction >= 0.8 ? Color.orange : Color.secondary))
                    .monospacedDigit()
            }
        }
    }

    private var label: (emoji: String, title: String) {
        if progress.budget.categoryID == nil {
            return ("📊", "Все расходы")
        }
        if let category = store.category(for: progress.budget.categoryID) {
            return (category.emoji, category.name)
        }
        return ("❔", "Без категории")
    }

    private var color: Color {
        if progress.isOver { return .red }
        if progress.fraction >= 0.8 { return .orange }
        return .green
    }
}
