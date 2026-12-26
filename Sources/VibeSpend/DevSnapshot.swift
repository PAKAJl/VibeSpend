#if DEBUG
import AppKit
import SwiftUI
import VibeSpendCore

/// Dev-only hook: `swift run VibeSpend --snapshot <dir>` renders the panel
/// tabs to PNG files and exits, so the layout can be checked without
/// screen-recording permissions. Compiled out of release builds.
@MainActor
enum DevSnapshot {
    private enum SnapshotError: Error, CustomStringConvertible {
        case renderFailed

        var description: String { "ImageRenderer returned no image" }
    }

    /// Dev-only: `VIBESPEND_DIAGNOSE=1` prints the app's windows after launch and exits.
    static func diagnoseIfRequested() {
        guard ProcessInfo.processInfo.environment["VIBESPEND_DIAGNOSE"] == "1" else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            print("DIAG windows: \(NSApp.windows.count)")
            for (index, window) in NSApp.windows.enumerated() {
                print("DIAG[\(index)] class=\(type(of: window)) level=\(window.level.rawValue) visible=\(window.isVisible) frame=\(window.frame)")
            }
            exit(0)
        }
    }

    static func runIfRequested() {
        let arguments = CommandLine.arguments
        guard let flagIndex = arguments.firstIndex(of: "--snapshot"), flagIndex + 1 < arguments.count else {
            return
        }
        let directory = URL(fileURLWithPath: arguments[flagIndex + 1], isDirectory: true)
        do {
            try renderAll(to: directory)
            print("Snapshots written to \(directory.path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Snapshot failed: \(error)\n".utf8))
            exit(1)
        }
    }

    private static func renderAll(to directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let store = ExpenseStore(
            fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("VibeSpendSnapshot-\(UUID().uuidString)", isDirectory: true)
                .appendingPathComponent("store.json")
        )
        let sync = SyncEngine(store: store, tokenStore: InMemoryTokenStore())
        // Documentation address (RFC 5737 TEST-NET-1), never a real server.
        sync.configure(
            serverURLString: "http://192.0.2.10:8787",
            token: "demo-token-demo-token",
            enabled: false
        )

        let calendar = Calendar.current
        let now = Date()
        // Separate maps: both lists contain a "Прочее" entry with different ids.
        let ids = Dictionary(uniqueKeysWithValues: store.categories.map { ($0.name, $0.id) })
        let incomeIDs = Dictionary(uniqueKeysWithValues: store.incomeCategories.map { ($0.name, $0.id) })
        func at(daysAgo: Int, _ hour: Int, _ minute: Int) -> Date {
            let base = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base) ?? base
        }

        // Today (always "today" relative to the real clock used by the store).
        store.add(amountMinor: 45_000, categoryID: ids["Еда"], note: "Бизнес-ланч", at: now.addingTimeInterval(-3_600))
        store.add(amountMinor: 7_500, categoryID: ids["Транспорт"], note: "Метро", at: now.addingTimeInterval(-7_200))
        store.add(amountMinor: 124_050, categoryID: ids["Дом"], note: "Продукты на неделю", at: now.addingTimeInterval(-10_800))
        // Yesterday and a previous month for the history tab.
        store.add(amountMinor: 32_000, categoryID: ids["Развлечения"], note: "Кино", at: at(daysAgo: 1, 20, 15))
        store.add(amountMinor: 18_000, categoryID: ids["Здоровье"], note: "Аптека", at: at(daysAgo: 1, 11, 40))
        store.add(amountMinor: 89_900, categoryID: ids["Дом"], note: "Коммуналка", at: at(daysAgo: 40, 9, 5))
        // Incomes: today, yesterday and a previous month.
        store.addIncome(amountMinor: 12_000_000, sourceID: incomeIDs["Зарплата"], note: "Зарплата за декабрь", at: at(daysAgo: 0, 10, 0))
        store.addIncome(amountMinor: 2_500_000, sourceID: incomeIDs["Фриланс"], note: "Лендинг", at: at(daysAgo: 1, 18, 30))
        store.addIncome(amountMinor: 350_000, sourceID: incomeIDs["Подарки"], note: "Новый год", at: at(daysAgo: 40, 14, 0))
        // Budgets with different states: over (Еда 450/400), warning (Транспорт 75/80), ok (Дом 1 240,50/20 000), overall ok.
        store.setBudgets([
            (categoryID: nil, limitMinor: 6_000_000),
            (categoryID: ids["Еда"], limitMinor: 40_000),
            (categoryID: ids["Транспорт"], limitMinor: 8_000),
            (categoryID: ids["Дом"], limitMinor: 2_000_000),
        ])

        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            for tab in PanelTab.allCases {
                let view = MenuBarContentView(store: store, sync: sync, initialTab: tab)
                try render(view, name: "\(tab.rawValue)-\(suffix)", scheme: scheme, to: directory)
            }
            if let expense = store.data.expenses.first(where: { $0.note == "Бизнес-ланч" }) {
                let editor = EntryEditorCard(store: store, original: store.item(for: expense), onSaved: {}, onCancel: {})
                    .padding(12)
                try render(editor, name: "editor-\(suffix)", scheme: scheme, to: directory)
            }
            let budgetsEditor = VStack {
                BudgetEditorView(store: store)
                Spacer()
            }
            .padding(14)
            try render(budgetsEditor, name: "budgets-\(suffix)", scheme: scheme, to: directory)
            try render(AnalyticsView(store: store), name: "analytics-\(suffix)", scheme: scheme, to: directory)
        }
    }

    private static func render(_ view: some View, name: String, scheme: ColorScheme, to directory: URL) throws {
        _ = NSApplication.shared

        let content = view
            .frame(width: 340, height: 470)
            .background(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "ru_RU"))

        let frame = NSRect(x: 0, y: 0, width: 340, height: 470)
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)

        let hosting = NSHostingView(rootView: content)
        hosting.frame = frame
        hosting.appearance = appearance

        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderOut(nil)

        // Let SwiftUI lay out and draw the AppKit-backed controls (TextFields, ScrollViews).
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        guard let representation = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw SnapshotError.renderFailed
        }
        hosting.cacheDisplay(in: hosting.bounds, to: representation)
        guard let data = representation.representation(using: .png, properties: [:]) else {
            throw SnapshotError.renderFailed
        }
        try data.write(to: directory.appendingPathComponent("\(name).png"))
    }
}
#endif
