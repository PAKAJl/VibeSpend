import SwiftUI
import VibeSpendCore

struct TodayTabView: View {
    let store: ExpenseStore
    let sync: SyncEngine

    @State private var amountText = ""
    @State private var noteText = ""
    @State private var selectedCategoryID: UUID?
    @State private var errorMessage: String?
    @State private var editing: HistoryItem?
    @FocusState private var amountFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let editing {
                EntryEditorCard(
                    store: store,
                    original: editing,
                    onSaved: {
                        self.editing = nil
                        sync.requestSync()
                    },
                    onCancel: { self.editing = nil }
                )
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 10)
            } else {
                quickAdd
                    .padding(.horizontal, 12)
                    .padding(.top, 12)
                    .padding(.bottom, 10)
            }

            Divider()

            list
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            totals
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .onAppear {
            if selectedCategoryID == nil {
                selectedCategoryID = store.categories.first?.id
            }
        }
        .onChange(of: store.categories) { _, newCategories in
            if let selected = selectedCategoryID, !newCategories.contains(where: { $0.id == selected }) {
                selectedCategoryID = newCategories.first?.id
            }
        }
        .onChange(of: store.expenses.map(\.id)) { _, ids in
            if let editing, !ids.contains(editing.id) {
                self.editing = nil
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(120))
            amountFocused = true
        }
    }

    // MARK: - Quick add

    private var quickAdd: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TextField("Сумма", text: $amountText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .focused($amountFocused)
                    .onSubmit(submit)
                    .onChange(of: amountText) { _, _ in errorMessage = nil }

                Text(store.currencySymbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(errorMessage == nil ? Color.clear : Color.red.opacity(0.55), lineWidth: 1)
            )

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }

            if store.categories.isEmpty {
                Text("Категорий нет — добавь их в настройках")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(store.categories) { category in
                            categoryChip(category)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            TextField("Комментарий (необязательно)", text: $noteText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .onSubmit(submit)
        }
    }

    private func categoryChip(_ category: VibeSpendCore.Category) -> some View {
        let isSelected = selectedCategoryID == category.id
        return Button {
            selectedCategoryID = category.id
        } label: {
            HStack(spacing: 4) {
                Text(category.emoji)
                Text(category.name)
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(isSelected ? Color.accentColor.opacity(0.8) : Color.clear, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(category.name)

    }

    // MARK: - Today's list

    private var list: some View {
        let today = store.todayExpenses()
        return Group {
            if today.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "tray")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text("Сегодня трат пока нет")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(today) { expense in
                            let item = store.item(for: expense)
                            EntryRow(store: store, item: item, sync: sync, onEdit: { editing = item })
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    // MARK: - Totals

    private var totals: some View {
        VStack(spacing: 7) {
            if let overall = store.budgetProgress().first(where: { $0.budget.categoryID == nil }) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(budgetColor(overall))
                        .frame(width: 6, height: 6)
                    Text("Бюджет месяца")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Spacer(minLength: 4)
                    Text("\(AmountFormatter.string(minor: overall.spentMinor, symbol: store.currencySymbol)) / \(AmountFormatter.string(minor: overall.budget.limitMinor, symbol: store.currencySymbol))")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(overall.isOver ? Color.red : (overall.fraction >= 0.8 ? Color.orange : Color.secondary))
                        .lineLimit(1)
                }
            }
            HStack(alignment: .top) {
                totalBlock(title: "Сегодня", minor: store.todayTotalMinor, alignment: .leading)
                Spacer()
                totalBlock(title: "В этом месяце", minor: store.monthTotalMinor, alignment: .trailing)
            }
        }
    }

    private func budgetColor(_ progress: BudgetProgress) -> Color {
        if progress.isOver { return .red }
        if progress.fraction >= 0.8 { return .orange }
        return .green
    }

    private func totalBlock(title: String, minor: Int, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(AmountFormatter.string(minor: minor, symbol: store.currencySymbol))
                .font(.system(size: 14, weight: .semibold, design: .rounded))
                .monospacedDigit()
        }
    }

    // MARK: - Submit

    private func submit() {
        let trimmedAmount = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAmount.isEmpty else {
            errorMessage = "Введи сумму"
            amountFocused = true
            return
        }
        guard let minor = AmountParser.parseMinor(trimmedAmount) else {
            errorMessage = "Некорректная сумма — например, 450 или 1 234,50"
            amountFocused = true
            return
        }

        let categoryID = selectedCategoryID ?? store.categories.first?.id
        guard store.add(amountMinor: minor, categoryID: categoryID, note: noteText) != nil else {
            errorMessage = "Не удалось сохранить трату"
            return
        }

        amountText = ""
        noteText = ""
        errorMessage = nil
        amountFocused = true
        sync.requestSync()
    }
}
