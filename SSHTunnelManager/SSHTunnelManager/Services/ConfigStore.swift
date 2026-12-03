import Foundation
import os

private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "SSHTunnelManager",
    category: "ConfigStore"
)

/// The on-disk tunnel list.
///
/// Path: `~/Library/Application Support/SSHTunnelManager/tunnels.json`
/// (`FileManager.applicationSupportDirectory` + `SSHTunnelManager` + `tunnels.json`).
///
/// Current format, also what Export writes: a JSON array of sidebar items,
/// pretty-printed with sorted keys. Each element is either
/// `{"kind":"tunnel","tunnel":{...}}` or `{"kind":"divider","divider":{...}}`.
/// A legacy file is a bare JSON array of tunnel objects (no `kind`); it is
/// still read and wrapped as tunnel items.
enum TunnelConfigFile {
    static let directoryName = "SSHTunnelManager"
    static let filename = "tunnels.json"

    enum ReadError: Error, Equatable {
        case invalid
        case duplicateIDs
    }

    static func encode(_ items: [SidebarItem]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(items)
    }

    /// Same acceptance rules as loading the app's own file: current sidebar
    /// items, otherwise a legacy tunnel array. Throws instead of substituting
    /// an empty list, so a bad import cannot wipe the current configuration.
    static func decode(_ data: Data) throws -> [SidebarItem] {
        if let items = try? JSONDecoder().decode([SidebarItem].self, from: data) {
            return items
        }
        if let tunnels = try? JSONDecoder().decode([Tunnel].self, from: data) {
            return tunnels.map { .tunnel($0) }
        }
        throw ReadError.invalid
    }

    static func validateUniqueIDs(_ items: [SidebarItem]) throws {
        var seen = Set<UUID>()
        for item in items where !seen.insert(item.id).inserted {
            throw ReadError.duplicateIDs
        }
    }

    /// How an imported list lines up with tunnels that are already running.
    /// Mirrors `updateTunnel` / `deleteTunnel`: an active tunnel is left alone
    /// when its connection is unchanged, restarted when the connection changed,
    /// and disconnected when the file drops it. New tunnels are not started.
    static func plan(
        current: [SidebarItem],
        imported: [SidebarItem],
        activeIDs: Set<UUID>
    ) -> ConfigurationImportPlan {
        if current == imported {
            return ConfigurationImportPlan(items: current, disconnect: [], restartIDs: [])
        }

        let importedIDs = Set(imported.map(\.id))
        var disconnect: [Tunnel] = []
        var restartIDs: [UUID] = []

        for tunnel in current.tunnels where !importedIDs.contains(tunnel.id) && activeIDs.contains(tunnel.id) {
            disconnect.append(tunnel)
        }

        for tunnel in imported.tunnels {
            guard let existing = current.tunnels.first(where: { $0.id == tunnel.id }) else { continue }
            guard activeIDs.contains(tunnel.id), !existing.hasSameConnection(as: tunnel) else { continue }
            disconnect.append(existing)
            restartIDs.append(tunnel.id)
        }

        return ConfigurationImportPlan(items: imported, disconnect: disconnect, restartIDs: restartIDs)
    }
}

struct ConfigurationImportPlan: Equatable {
    var items: [SidebarItem]
    /// Active tunnels to disconnect before installing `items`.
    var disconnect: [Tunnel]
    /// Subset of `disconnect` that should connect again once `items` is installed.
    var restartIDs: [UUID]
}

actor ConfigStore {
    private let fileURL: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appFolder = appSupport.appendingPathComponent(TunnelConfigFile.directoryName, isDirectory: true)

        // Create directory if needed
        try? FileManager.default.createDirectory(at: appFolder, withIntermediateDirectories: true)

        self.fileURL = appFolder.appendingPathComponent(TunnelConfigFile.filename)
    }

    func load() -> [SidebarItem] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }

        do {
            let data = try Data(contentsOf: fileURL)
            return try TunnelConfigFile.decode(data)
        } catch {
            logger.error("Failed to load tunnels: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    func save(_ items: [SidebarItem]) {
        do {
            let data = try TunnelConfigFile.encode(items)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            logger.error("Failed to save tunnels: \(error.localizedDescription, privacy: .public)")
        }
    }
}
