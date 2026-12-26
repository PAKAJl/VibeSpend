import SwiftUI
import VibeSpendCore

/// Inline form for editing an existing entry: amount, category/source chip and note.
/// The entry date is kept; totals and history update as soon as `save()` succeeds.
struct EntryEditorCard: View {
    let store: ExpenseStore
    let original: HistoryItem
    let onSaved: () -> Void
    let onCancel: () -> Void

    @State private var amountText: String
    @State private var noteText: String
    @State private var selectedCategoryID: UUID?
    @State private var errorMessage: String?
    @FocusState private var amountFocused: Bool

    init(
        store: ExpenseStore,
        original: HistoryItem,
        onSaved: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.store = store
        self.original = original
        self.onSaved = onSaved
        self.onCancel = onCancel
        _amountText = State(initialValue: AmountFormatter.string(minor: original.amountMinor, symbol: ""))
        _noteText = State(initialValue: original.note)
        _selectedCategoryID = State(initialValue: original.categoryID)
    }

    private var categories: [VibeSpendCore.Category] {
        original.kind == .income ? store.incomeCategories : store.categories
    }

    private var tint: Color {
        original.kind == .income ? .green : .accentColor
    }

    private var title: String {
        original.kind == .income ? "Изменить доход" : "Изменить трату"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "pencil")
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .textCase(.uppercase)
                Spacer()
            }
            .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TextField("Сумма", text: $amountText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .focused($amountFocused)
                    .onSubmit(save)
                    .onChange(of: amountText) { _, _ in errorMessage = nil }
                Text(store.currencySymbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.08))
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

            if categories.isEmpty {
                Text("Категорий нет — добавь их в настройках")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(categories) { category in
                            chip(category)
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
                .onSubmit(save)

            HStack(spacing: 6) {
                Button(action: save) {
                    Text("Сохранить")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tint)
                        )
                        .foregroundStyle(Color.white)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: onCancel) {
                    Text("Отмена")
                        .font(.system(size: 12))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(80))
            amountFocused = true
        }
    }

    private func chip(_ category: VibeSpendCore.Category) -> some View {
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
                    .fill(isSelected ? tint.opacity(0.22) : Color.primary.opacity(0.06))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(isSelected ? tint.opacity(0.8) : Color.clear, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(category.name)
    }

    private func save() {
        let trimmed = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Введи сумму"
            amountFocused = true
            return
        }
        guard let minor = AmountParser.parseMinor(trimmed) else {
            errorMessage = "Некорректная сумма — например, 450 или 1 234,50"
            amountFocused = true
            return
        }

        let categoryID = selectedCategoryID ?? categories.first?.id
        let saved: Bool
        switch original.kind {
        case .expense:
            saved = store.updateExpense(id: original.id, amountMinor: minor, categoryID: categoryID, note: noteText)
        case .income:
            saved = store.updateIncome(id: original.id, amountMinor: minor, sourceID: categoryID, note: noteText)
        }

        if saved {
            onSaved()
        } else {
            errorMessage = "Не удалось сохранить — запись уже удалена?"
        }
    }
}
