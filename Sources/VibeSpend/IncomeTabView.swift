import SwiftUI
import VibeSpendCore

/// "Доходы" tab: quick-add of income entries plus today's incomes and income totals.
struct IncomeTabView: View {
    let store: ExpenseStore
    let sync: SyncEngine

    @State private var amountText = ""
    @State private var noteText = ""
    @State private var selectedSourceID: UUID?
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
            if selectedSourceID == nil {
                selectedSourceID = store.incomeCategories.first?.id
            }
        }
        .onChange(of: store.incomeCategories) { _, newSources in
            if let selected = selectedSourceID, !newSources.contains(where: { $0.id == selected }) {
                selectedSourceID = newSources.first?.id
            }
        }
        .onChange(of: store.incomes.map(\.id)) { _, ids in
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
                    .fill(Color.green.opacity(0.09))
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

            if store.incomeCategories.isEmpty {
                Text("Источников нет — добавь их в настройках")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(store.incomeCategories) { source in
                            sourceChip(source)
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

    private func sourceChip(_ source: VibeSpendCore.Category) -> some View {
        let isSelected = selectedSourceID == source.id
        return Button {
            selectedSourceID = source.id
        } label: {
            HStack(spacing: 4) {
                Text(source.emoji)
                Text(source.name)
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? Color.green.opacity(0.22) : Color.primary.opacity(0.06))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke(isSelected ? Color.green.opacity(0.8) : Color.clear, lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(source.name)
    }

    // MARK: - Today's incomes

    private var list: some View {
        let today = store.todayIncomes()
        return Group {
            if today.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                    Text("Доходов сегодня пока нет")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(today) { income in
                            let item = store.item(for: income)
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
        HStack(alignment: .top) {
            totalBlock(title: "Сегодня", minor: store.todayIncomeMinor, alignment: .leading)
            Spacer()
            totalBlock(title: "В этом месяце", minor: store.monthIncomeMinor, alignment: .trailing)
        }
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
                .foregroundStyle(minor > 0 ? Color.green : Color.primary)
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

        let sourceID = selectedSourceID ?? store.incomeCategories.first?.id
        guard store.addIncome(amountMinor: minor, sourceID: sourceID, note: noteText) != nil else {
            errorMessage = "Не удалось сохранить доход"
            return
        }

        amountText = ""
        noteText = ""
        errorMessage = nil
        amountFocused = true
        sync.requestSync()
    }
}
