import AppKit

/// What a command-line diagnostic mode may change and must put back: the app's stored preferences
/// (settings and shortcuts alike) and the general clipboard.
///
/// Those modes drive the real `SettingsStore`, `HotkeyBindings` and pasteboard, because the point
/// is to exercise the shipping code paths. Restoring afterwards is what keeps running one from
/// quietly reconfiguring the user's copy.
@MainActor
struct DiagnosticSnapshot {
    private let domainName: String
    private let preferences: [String: Any]?
    private let clipboard: [[NSPasteboard.PasteboardType: Data]]

    static func take() -> DiagnosticSnapshot {
        let domainName = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        let items = NSPasteboard.general.pasteboardItems ?? []
        let clipboard = items.map { item in
            var contents: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { contents[type] = data }
            }
            return contents
        }
        return DiagnosticSnapshot(
            domainName: domainName,
            preferences: UserDefaults.standard.persistentDomain(forName: domainName),
            clipboard: clipboard
        )
    }

    func restore() {
        if let preferences {
            UserDefaults.standard.setPersistentDomain(preferences, forName: domainName)
        } else {
            UserDefaults.standard.removePersistentDomain(forName: domainName)
        }
        UserDefaults.standard.synchronize()

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let items = clipboard.map { contents -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in contents { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }
}
