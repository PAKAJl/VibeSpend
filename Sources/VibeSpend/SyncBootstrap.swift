import Foundation
import VibeSpendCore

/// One-time setup helper:
/// `VibeSpend --configure-sync <url> <token>` stores the token in the app's data
/// folder (mode 0600), enables sync, waits briefly for the first sync and exits
/// without showing UI.
@MainActor
enum SyncBootstrap {
    struct Configuration {
        let url: String
        let token: String
    }

    static func configuration(from arguments: [String]) -> Configuration? {
        guard let index = arguments.firstIndex(of: "--configure-sync"), index + 2 < arguments.count else {
            return nil
        }
        return Configuration(url: arguments[index + 1], token: arguments[index + 2])
    }

    static func run(_ configuration: Configuration) -> Never {
        let store = ExpenseStore()
        let engine = SyncEngine(store: store)
        engine.configure(serverURLString: configuration.url, token: configuration.token, enabled: true)

        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if case .synced = engine.phase { break }
            if case .failed = engine.phase { break }
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        switch engine.phase {
        case .synced(let date):
            print("sync configured: last sync \(date), rev \(engine.rev), pending entries \(store.data.dirtyEntryIDs.count)")
        case .failed(let message):
            print("sync saved, but first sync failed: \(message)")
        default:
            print("sync saved, but first sync did not finish in time")
        }
        exit(0)
    }
}
