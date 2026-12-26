import SwiftUI
import VibeSpendCore

struct SettingsTabView: View {
    let store: ExpenseStore
    var sync: SyncEngine?

    @State private var currencyText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                section("Валюта") {
                    HStack(spacing: 6) {
                        TextField("₽", text: $currencyText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 14, weight: .semibold))
                            .multilineTextAlignment(.center)
                            .frame(width: 56)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.primary.opacity(0.06))
                            )
                            .onSubmit(applyCurrency)

                        Button("Сохранить", action: applyCurrency)
                            .controlSize(.small)

                        Spacer(minLength: 4)

                        Text(AmountFormatter.string(minor: 124_050, symbol: store.currencySymbol))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }

                section("Строка меню") {
                    VStack(alignment: .leading, spacing: 6) {
                        Picker("Строка меню", selection: menuBarModeBinding) {
                            Text("Расходы").tag(MenuBarMode.spending)
                            Text("Баланс").tag(MenuBarMode.balance)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Text(store.menuBarMode == .spending
                             ? "Траты за сегодня: −1 240 ₽"
                             : "Доходы минус траты за сегодня: +500 ₽ или −1 240 ₽")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }

                if let sync {
                    section("Синхронизация") {
                        SyncSettingsView(sync: sync)
                    }
                }

                CategoryListEditor(
                    title: "Категории расходов",
                    categories: store.categories,
                    placeholder: "Новая категория",
                    deleteHelp: "Удалить категорию",
                    onDelete: { id in
                        withAnimation(.snappy(duration: 0.15)) { store.deleteCategory(id: id) }
                    },
                    onAdd: { name, emoji in store.addCategory(name: name, emoji: emoji) != nil }
                )

                CategoryListEditor(
                    title: "Источники дохода",
                    categories: store.incomeCategories,
                    placeholder: "Новый источник",
                    deleteHelp: "Удалить источник",
                    onDelete: { id in
                        withAnimation(.snappy(duration: 0.15)) { store.deleteIncomeSource(id: id) }
                    },
                    onAdd: { name, emoji in store.addIncomeSource(name: name, emoji: emoji) != nil }
                )

                if let lastError = store.lastError {
                    Text("Не удалось сохранить данные: \(lastError)")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }

                Text("Данные хранятся только на этом Mac")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .help(store.fileURL.path)
            }
            .padding(14)
        }
        .onAppear {
            currencyText = store.currencySymbol
        }
    }

    private var menuBarModeBinding: Binding<MenuBarMode> {
        Binding(
            get: { store.menuBarMode },
            set: { store.setMenuBarMode($0) }
        )
    }

    @ViewBuilder
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            content()
        }
    }

    private func applyCurrency() {
        store.setCurrencySymbol(currencyText)
        currencyText = store.currencySymbol
    }
}

/// Sync settings: toggle, server URL, token and the current sync status.
private struct SyncSettingsView: View {
    let sync: SyncEngine

    @State private var urlText = ""
    @State private var tokenText = ""
    @State private var enabled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Включить синхронизацию", isOn: $enabled)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .onChange(of: enabled) { _, newValue in
                    guard newValue != sync.enabled else { return }
                    sync.configure(serverURLString: urlText, token: tokenText, enabled: newValue)
                }

            TextField("http://<IP сервера в VPN>:8787", text: $urlText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
                .onSubmit(save)

            HStack(spacing: 6) {
                SecureField("Токен", text: $tokenText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .onSubmit(save)
                Button("Сохранить", action: save)
                    .controlSize(.small)
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 2)
                if sync.enabled {
                    Button("Синхронизировать") {
                        sync.requestSync()
                    }
                    .controlSize(.small)
                    .font(.system(size: 10))
                }
            }
        }
        .onAppear {
            urlText = sync.serverURLString
            tokenText = sync.token
            enabled = sync.enabled
        }
    }

    private var statusText: String {
        switch sync.phase {
        case .disabled: "Выключено"
        case .idle: "Готово к синхронизации"
        case .syncing: "Синхронизация…"
        case .synced(let date): "Синхронизировано в \(Formatters.time(date))"
        case .failed(let message): message
        }
    }

    private var statusColor: Color {
        switch sync.phase {
        case .synced: .green
        case .failed: .orange
        case .syncing: .accentColor
        case .disabled, .idle: .secondary
        }
    }

    private func save() {
        sync.configure(serverURLString: urlText, token: tokenText, enabled: enabled)
        urlText = sync.serverURLString
        tokenText = sync.token
    }
}

/// Editable list of categories or income sources: rows with delete buttons plus an add row.
private struct CategoryListEditor: View {
    let title: String
    let categories: [VibeSpendCore.Category]
    let placeholder: String
    let deleteHelp: String
    let onDelete: (UUID) -> Void
    let onAdd: (String, String) -> Bool

    @State private var name = ""
    @State private var emoji = ""
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            VStack(spacing: 4) {
                ForEach(categories) { category in
                    HStack(spacing: 8) {
                        Text(category.emoji)
                            .font(.system(size: 15))
                            .frame(width: 22)
                        Text(category.name)
                            .font(.system(size: 13))
                        Spacer()
                        Button {
                            onDelete(category.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(deleteHelp)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                }
            }

            HStack(spacing: 6) {
                TextField("🏷️", text: $emoji)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .frame(width: 34)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                TextField(placeholder, text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
                    .onSubmit(add)
                    .onChange(of: name) { _, _ in errorMessage = nil }
                Button("Добавить", action: add)
                    .controlSize(.small)
            }
            .padding(.top, 4)

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
            }
        }
    }

    private func add() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "Введи название"
            return
        }
        guard onAdd(name, emoji) else {
            errorMessage = "Не удалось добавить"
            return
        }
        name = ""
        emoji = ""
        errorMessage = nil
    }
}
