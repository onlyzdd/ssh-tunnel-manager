import Foundation

// Run from the repository root:
// swiftc SSHTunnelManager/SSHTunnelManager/Models/Tunnel.swift \
//   SSHTunnelManager/SSHTunnelManager/Services/ConfigStore.swift \
//   SSHTunnelManager/Tests/TunnelConfigFileTests.swift -o /tmp/tunnel-config-tests
// /tmp/tunnel-config-tests
@main
struct TunnelConfigFileTests {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    static func main() throws {
        try roundTripSidebarItems()
        try legacyTunnelArray()
        try rejectsInvalidAndDuplicates()
        try keepsUnchangedRunningTunnel()
        try restartsRunningTunnelWhenConnectionChanges()
        try disconnectsRunningTunnelMissingFromFile()
        try leavesStoppedTunnelsStopped()
        print("ok")
    }

    static func roundTripSidebarItems() throws {
        let tunnelID = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
        let dividerID = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
        let items: [SidebarItem] = [
            .divider(GroupDivider(id: dividerID, title: "Work")),
            .tunnel(Tunnel(
                id: tunnelID,
                name: "Database",
                host: "db",
                port: 22,
                useAlias: true
            ))
        ]

        let data = try TunnelConfigFile.encode(items)
        let text = String(decoding: data, as: UTF8.self)
        if !text.contains("\n") {
            throw Failure(description: "export is not pretty-printed")
        }
        if let dividerKey = text.range(of: "\"divider\""),
           let kindKey = text.range(of: "\"kind\""),
           dividerKey.lowerBound > kindKey.lowerBound {
            throw Failure(description: "keys are not sorted: divider should precede kind")
        }
        guard text.contains("\"kind\""), text.contains("\"tunnel\"") else {
            throw Failure(description: "export is missing sidebar kind wrapper: \(text)")
        }

        let decoded = try TunnelConfigFile.decode(data)
        if decoded != items {
            throw Failure(description: "round trip changed the sidebar items")
        }
    }

    static func legacyTunnelArray() throws {
        let json = """
        [
          {
            "autoConnect": true,
            "host": "db.internal",
            "id": "11111111-1111-1111-1111-111111111111",
            "localHost": "127.0.0.1",
            "localPort": 5432,
            "name": "Database",
            "port": 22,
            "remoteHost": "10.0.0.5",
            "remotePort": 5432
          }
        ]
        """
        let decoded = try TunnelConfigFile.decode(Data(json.utf8))
        guard decoded.count == 1, let tunnel = decoded[0].tunnel else {
            throw Failure(description: "legacy array did not become one tunnel item")
        }
        if tunnel.useAlias {
            throw Failure(description: "legacy tunnel without useAlias should stay in host mode")
        }
        if tunnel.portMappings.count != 1
            || tunnel.portMappings[0].localPort != 5432
            || tunnel.portMappings[0].remotePort != 5432
            || tunnel.portMappings[0].forward != .local {
            throw Failure(description: "legacy single mapping was not migrated")
        }
        if !tunnel.autoConnect || tunnel.host != "db.internal" {
            throw Failure(description: "legacy fields were not preserved")
        }
    }

    static func rejectsInvalidAndDuplicates() throws {
        do {
            _ = try TunnelConfigFile.decode(Data("{\"tunnels\":[]}".utf8))
            throw Failure(description: "a JSON object was accepted as a configuration")
        } catch TunnelConfigFile.ReadError.invalid {
        } catch {
            throw Failure(description: "unexpected invalid-file error: \(error)")
        }

        let id = UUID(uuidString: "CCCCCCCC-CCCC-CCCC-CCCC-CCCCCCCCCCCC")!
        let duplicated: [SidebarItem] = [
            .tunnel(Tunnel(id: id, name: "One", host: "a")),
            .tunnel(Tunnel(id: id, name: "Two", host: "b"))
        ]
        do {
            try TunnelConfigFile.validateUniqueIDs(duplicated)
            throw Failure(description: "duplicate ids were accepted")
        } catch TunnelConfigFile.ReadError.duplicateIDs {
        } catch {
            throw Failure(description: "unexpected duplicate error: \(error)")
        }

        let empty = try TunnelConfigFile.decode(Data("[]".utf8))
        if !empty.isEmpty {
            throw Failure(description: "empty array should be an empty configuration")
        }
    }

    static func keepsUnchangedRunningTunnel() throws {
        let id = UUID(uuidString: "DDDDDDDD-DDDD-DDDD-DDDD-DDDDDDDDDDDD")!
        let original = sample(id: id, host: "db")
        var renamed = original
        renamed.name = "Renamed"
        let plan = TunnelConfigFile.plan(
            current: [.tunnel(original)],
            imported: [.tunnel(renamed)],
            activeIDs: [id]
        )
        if !plan.disconnect.isEmpty || !plan.restartIDs.isEmpty {
            throw Failure(description: "a name change disconnected a running tunnel")
        }
        if plan.items != [.tunnel(renamed)] {
            throw Failure(description: "name change was not applied")
        }
    }

    static func restartsRunningTunnelWhenConnectionChanges() throws {
        let id = UUID(uuidString: "EEEEEEEE-EEEE-EEEE-EEEE-EEEEEEEEEEEE")!
        let original = sample(id: id, host: "db")
        var changed = original
        changed.host = "other"
        let plan = TunnelConfigFile.plan(
            current: [.tunnel(original)],
            imported: [.tunnel(changed)],
            activeIDs: [id]
        )
        if plan.disconnect.map(\.id) != [id] || plan.restartIDs != [id] {
            throw Failure(description: "a changed running tunnel was not restarted: \(plan.disconnect.map(\.id)) \(plan.restartIDs)")
        }
    }

    static func disconnectsRunningTunnelMissingFromFile() throws {
        let kept = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!
        let dropped = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let plan = TunnelConfigFile.plan(
            current: [
                .tunnel(sample(id: kept, host: "db")),
                .tunnel(sample(id: dropped, host: "gone"))
            ],
            imported: [.tunnel(sample(id: kept, host: "db"))],
            activeIDs: [kept, dropped]
        )
        if plan.disconnect.map(\.id) != [dropped] || !plan.restartIDs.isEmpty {
            throw Failure(description: "a tunnel missing from the file was not only disconnected")
        }
    }

    static func leavesStoppedTunnelsStopped() throws {
        let existing = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
        let added = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-FFFFFFFFFFFF")!
        let original = sample(id: existing, host: "db")
        var changed = original
        changed.host = "other"
        var addedTunnel = sample(id: added, host: "new")
        addedTunnel.autoConnect = true
        let plan = TunnelConfigFile.plan(
            current: [.tunnel(original)],
            imported: [
                .tunnel(changed),
                .tunnel(addedTunnel)
            ],
            activeIDs: []
        )
        if !plan.disconnect.isEmpty || !plan.restartIDs.isEmpty {
            throw Failure(description: "a stopped or new tunnel was started")
        }
    }

    static func sample(id: UUID, host: String) -> Tunnel {
        Tunnel(id: id, name: "Database", host: host, port: 22, useAlias: true)
    }
}
