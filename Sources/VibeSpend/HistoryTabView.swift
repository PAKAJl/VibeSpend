import SwiftUI
import VibeSpendCore

/// "История" tab: expenses and incomes merged by month and day, with net totals.
struct HistoryTabView: View {
    let store: ExpenseStore
    var sync: SyncEngine?
    @State private var editing: HistoryItem?

    var body: some View {
        VStack(spacing: 0) {
            if let editing {
                EntryEditorCard(
                    store: store,
                    original: editing,
                    onSaved: {
                        self.editing = nil
                        sync?.requestSync()
                    },
                    onCancel: { self.editing = nil }
                )
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)
                Divider()
            }
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        let months = store.history()
        let budgetItems = store.budgetProgress()
        Group {
            if months.isEmpty && budgetItems.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text("Здесь появится история трат и доходов")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if !budgetItems.isEmpty {
                            BudgetCard(store: store, progress: budgetItems)
                        }
                        ForEach(months) { month in
                            monthSection(month)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    private func monthSection(_ month: MonthGroup) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(Formatters.monthTitle(month.monthStart))
                    .font(.system(size: 12, weight: .bold))
                Spacer()
                Text(store.signedString(minor: month.netMinor))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(netColor(month.netMinor))
                    .monospacedDigit()
            }
            .padding(.horizontal, 8)

            if month.incomeMinor > 0 {
                Text("Доходы \(store.signedString(minor: month.incomeMinor)) · Расходы \(store.signedString(minor: -month.expenseMinor))")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .padding(.horizontal, 8)
            }

            ForEach(month.days) { day in
                HStack(alignment: .firstTextBaseline) {
                    Text(Formatters.dayTitle(day.day))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(store.signedString(minor: day.netMinor))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(netColor(day.netMinor))
                        .monospacedDigit()
                }
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 2)

                ForEach(day.items) { item in
                    EntryRow(store: store, item: item, sync: sync, onEdit: { editing = item })
                }
            }
        }
    }

    private func netColor(_ netMinor: Int) -> Color {
        if netMinor > 0 { return .green }
        if netMinor < 0 { return .primary }
        return .secondary
    }
}
