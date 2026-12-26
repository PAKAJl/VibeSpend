import SwiftUI
import VibeSpendCore

/// One transaction row: category or income source, optional note, signed
/// amount, time and a delete button. Incomes are shown in green with `+`.
struct EntryRow: View {
    let store: ExpenseStore
    let item: HistoryItem
    var sync: SyncEngine?
    var onEdit: (() -> Void)?
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Text(item.emoji)
                .font(.system(size: 15))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                if !item.note.isEmpty {
                    Text(item.note)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 1) {
                Text(amountText)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(amountColor)
                    .lineLimit(1)
                Text(Formatters.time(item.date))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if let onEdit {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(isHovered ? Color.accentColor : Color.secondary.opacity(0.55))
                .help("Редактировать")
            }

            Button {
                withAnimation(.snappy(duration: 0.15)) {
                    switch item.kind {
                    case .expense:
                        store.delete(id: item.id)
                    case .income:
                        store.deleteIncome(id: item.id)
                    }
                }
                sync?.requestSync()
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(isHovered ? Color.red : Color.secondary.opacity(0.55))
            .help(item.kind == .expense ? "Удалить трату" : "Удалить доход")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.06 : 0))
        )
        .onHover { isHovered = $0 }
    }

    private var amountText: String {
        switch item.kind {
        case .expense:
            "−" + AmountFormatter.string(minor: item.amountMinor, symbol: store.currencySymbol)
        case .income:
            "+" + AmountFormatter.string(minor: item.amountMinor, symbol: store.currencySymbol)
        }
    }

    private var amountColor: Color {
        item.kind == .income ? .green : .primary
    }
}
