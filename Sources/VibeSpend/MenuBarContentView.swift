import SwiftUI
import VibeSpendCore

enum PanelTab: String, CaseIterable, Identifiable {
    case today
    case income
    case history
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Сегодня"
        case .income: "Доходы"
        case .history: "История"
        case .settings: "Настройки"
        }
    }
}

struct MenuBarContentView: View {
    let store: ExpenseStore
    let sync: SyncEngine
    @State private var tab: PanelTab

    init(store: ExpenseStore, sync: SyncEngine, initialTab: PanelTab = .today) {
        self.store = store
        self.sync = sync
        _tab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
            Divider()
            Group {
                switch tab {
                case .today:
                    TodayTabView(store: store, sync: sync)
                case .income:
                    IncomeTabView(store: store, sync: sync)
                case .history:
                    HistoryTabView(store: store, sync: sync)
                case .settings:
                    SettingsTabView(store: store, sync: sync)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 340, height: 470)
        .onAppear {
            sync.requestSync()
        }
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(PanelTab.allCases) { item in
                let isSelected = tab == item
                Button {
                    tab = item
                } label: {
                    Text(item.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
    }
}
