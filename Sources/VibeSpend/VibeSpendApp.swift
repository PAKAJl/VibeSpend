import Foundation
import SwiftUI
import VibeSpendCore

@main
@MainActor
struct VibeSpendApp: App {
    @State private var store: ExpenseStore
    @State private var sync: SyncEngine

    init() {
        if let configuration = SyncBootstrap.configuration(from: CommandLine.arguments) {
            SyncBootstrap.run(configuration)
        }
        #if DEBUG
        DevSnapshot.runIfRequested()
        DevSnapshot.diagnoseIfRequested()
        #endif
        let store = ExpenseStore()
        let sync = SyncEngine(store: store)
        _store = State(initialValue: store)
        _sync = State(initialValue: sync)
        sync.startAutoSync()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(store: store, sync: sync)
        } label: {
            Text(store.menuBarTitle)
        }
        .menuBarExtraStyle(.window)
    }
}
