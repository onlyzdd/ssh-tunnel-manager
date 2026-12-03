import SwiftUI

@MainActor
struct TunnelDetailView: View {
    let tunnel: Tunnel
    @Environment(TunnelManager.self) private var tunnelManager
    @Environment(\.uiLanguage) private var uiLanguage
    @FocusState private var focusedField: Field?

    @State private var editedTunnel: Tunnel
    // Derived from the working copy vs the saved tunnel, so it can never drift
    // out of sync with the actual edits (or with an immediate structural save).
    private var hasChanges: Bool { editedTunnel != tunnel }
    // Rare power-user knobs — keep them collapsed by default so they don't crowd
    // the common case, but auto-expand when one is already set.
    @State private var showJumpHost: Bool
    @State private var showExtraOptions: Bool
    @State private var showLocalCommand: Bool
    @State private var showCustomCommand: Bool
    @State private var showControlPath: Bool
    @State private var showMore: Bool
    @State private var isAliasPickerPresented = false
    // Name of the network service holding the default route ("Wi-Fi",
    // "Thunderbolt Bridge", …), resolved read-only in the background for the
    // system-proxy usage rows. nil until detected (or when the default route
    // isn't a networksetup service, e.g. a VPN utun) — rows show Wi-Fi then.
    @State private var activeNetworkService: String?
    /// Epoch of the configuration this draft was loaded from. Import bumps it
    /// so a stale draft is not written back over the file.
    @State private var loadedEpoch = 0
    @State private var suppressSave = false

    enum Field: Hashable {
        case name, host, port, identityFile, alias
        case mappingLocalHost(UUID), mappingLocalPort(UUID)
        case mappingRemoteHost(UUID), mappingRemotePort(UUID)
        case connectTimeout, aliveInterval, aliveCountMax
        case proxyJump, extraOptions
        case localCommand
        case customCommand
        case controlPath
    }

    init(tunnel: Tunnel) {
        self.tunnel = tunnel
        self._editedTunnel = State(initialValue: tunnel)
        self._showJumpHost = State(initialValue: !(tunnel.proxyJump ?? "").isEmpty)
        self._showExtraOptions = State(initialValue: !(tunnel.extraOptions ?? "").isEmpty)
        self._showLocalCommand = State(initialValue: !(tunnel.localCommand ?? "").isEmpty)
        self._showCustomCommand = State(initialValue: !(tunnel.customCommand ?? "").isEmpty)
        self._showControlPath = State(initialValue: !(tunnel.controlPath ?? "").isEmpty)
        self._showMore = State(initialValue: Self.needsMore(tunnel))
    }

    /// Power-user fields stay folded until one of them is already set.
    private static func needsMore(_ tunnel: Tunnel) -> Bool {
        tunnel.connectTimeout != nil
            || tunnel.serverAliveInterval != nil
            || tunnel.serverAliveCountMax != nil
            || tunnel.compression
            || tunnel.disableTCPKeepAlive
            || tunnel.skipHostKeyCheck
            || !(tunnel.localCommand ?? "").isEmpty
            || !(tunnel.customCommand ?? "").isEmpty
            || !(tunnel.controlPath ?? "").isEmpty
    }

    private var status: ConnectionStatus {
        tunnelManager.status(for: tunnel)
    }

    private var statusText: LocalizedStringKey {
        switch status {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting..."
        case .connected: return "Connected"
        }
    }

    private var statusColor: Color {
        switch status {
        case .disconnected: return .secondary
        case .connecting: return .yellow
        case .connected: return .green
        }
    }

    /// Why the tunnel last failed/dropped, while it isn't up. Drives the red
    /// "Failed" state and the reason row below the status line.
    private var lastError: String? {
        tunnelManager.lastError(for: tunnel)
    }

    /// True when the usage rows need the current network service name.
    /// This does not change just because a different tunnel with the same
    /// shape was selected, so the lookup task is not restarted per click.
    private var wantsNetworkService: Bool {
        editedTunnel.portMappings.contains { $0.forward == .dynamic }
    }

    /// Local ports this tunnel shares with others — checked against the live
    /// edits so the warning updates as you type a port number.
    private var portConflicts: [(port: Int, names: [String])] {
        tunnelManager.localPortConflicts(for: editedTunnel)
            .sorted { $0.key < $1.key }
            .map { (port: $0.key, names: $0.value) }
    }

    var body: some View {
        let _ = uiLanguage
        let _ = tunnelManager.configurationEpoch
        Form {
            Section {
                HStack {
                    StatusIndicator(status: status, isFailed: lastError != nil)
                    Group {
                        if lastError != nil {
                            Text("Failed")
                        } else {
                            Text(statusText)
                        }
                    }
                    .foregroundStyle(lastError != nil ? .red : statusColor)

                    Spacer()

                    Button(action: {
                        if hasChanges {
                            saveChanges()
                        }
                        tunnelManager.toggle(tunnel: editedTunnel)
                    }) {
                        if status != .disconnected {
                            Text("Disconnect")
                        } else {
                            Text("Connect")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(status != .disconnected ? .red : .green)
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)

                if let lastError {
                    Label(lastError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                        .textSelection(.enabled)
                }

                UsageRow(label: "SSH", value: sshCommand(for: editedTunnel))
            } header: {
                Text("Status")
            }

            // Right below Status, not at the bottom of the form — these are the
            // rows people actually come back for once a tunnel is set up, and
            // they shouldn't require scrolling past the whole editor.
            if status == .connected {
                Section {
                    ForEach(editedTunnel.portMappings) { mapping in
                        switch mapping.forward {
                        case .dynamic:
                            UsageRow(label: "Proxy", value: "\(mapping.localHost):\(mapping.localPort)")
                            UsageRow(label: "socks5h", value: "socks5h://\(mapping.localHost):\(mapping.localPort)")
                            UsageRow(label: "socks5", value: "socks5://\(mapping.localHost):\(mapping.localPort)")
                            // System-level proxy stays a pair of short, glanceable
                            // terminal commands the user can audit before running —
                            // the app itself never touches system settings, so a
                            // crash or dropped tunnel can't strand the system
                            // behind a dead proxy (issue #20). The service name is
                            // detected read-only by the app, see activeNetworkService.
                            let svc = activeNetworkService ?? "Wi-Fi"
                            UsageRow(
                                label: "Sys on",
                                value: "networksetup -setsocksfirewallproxy \"\(svc)\" \(mapping.localHost) \(mapping.localPort) && networksetup -setsocksfirewallproxystate \"\(svc)\" on"
                            )
                            UsageRow(
                                label: "Sys off",
                                value: "networksetup -setsocksfirewallproxystate \"\(svc)\" off"
                            )
                            Text("Sys on routes all of this Mac's traffic through the proxy (\(svc) is your current network service); Sys off restores it. Run them in a terminal; needs an admin account. Sys off stays shown here while the tunnel is down.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        case .remote:
                            UsageRow(
                                label: "R :\(mapping.remotePort)",
                                value: "server listens on \(mapping.remoteHost):\(mapping.remotePort) → \(mapping.localHost):\(mapping.localPort) here"
                            )
                        case .local:
                            UsageRow(
                                label: ":\(mapping.localPort)",
                                value: "http://\(mapping.localHost):\(mapping.localPort)"
                            )
                        }
                    }
                } header: {
                    Text("Usage")
                }
            } else if editedTunnel.portMappings.contains(where: { $0.forward == .dynamic }) {
                // Keep the Sys off line visible while the tunnel is down — it's
                // needed most right after a dead SOCKS tunnel left the system
                // behind an unreachable proxy, which is exactly when the
                // connected-only Usage section above disappears.
                Section {
                    let svc = activeNetworkService ?? "Wi-Fi"
                    UsageRow(
                        label: "Sys off",
                        value: "networksetup -setsocksfirewallproxystate \"\(svc)\" off"
                    )
                    Text("If you enabled the system-level SOCKS proxy while the tunnel was up, this restores direct internet access.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Usage")
                }
            }

            Section {
                TextField("Name", text: $editedTunnel.name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .name)
            } header: {
                Text("General")
            }

            Section {
                Picker("Mode", selection: $editedTunnel.useAlias) {
                    Text("SSH Alias").tag(true)
                    Text("Host").tag(false)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("modePicker")

                if editedTunnel.useAlias {
                    LabeledContent("Alias") {
                        HStack(spacing: 4) {
                            TextField("my-server", text: $editedTunnel.host)
                                .textFieldStyle(.roundedBorder)
                                .labelsHidden()
                                .focused($focusedField, equals: .alias)

                            Button {
                                isAliasPickerPresented = true
                            } label: {
                                Image(systemName: "chevron.up.chevron.down")
                            }
                            .buttonStyle(.borderless)
                            .help("Choose an alias from ~/.ssh/config")
                            .popover(isPresented: $isAliasPickerPresented) {
                                SSHConfigAliasPicker(
                                    selectedAlias: $editedTunnel.host,
                                    isPresented: $isAliasPickerPresented
                                )
                            }
                        }
                    }

                    Text("Uses ~/.ssh/config alias (no -i flag needed)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("Host") {
                        HStack(spacing: 4) {
                            TextField("user@server.com", text: $editedTunnel.host)
                                .textFieldStyle(.roundedBorder)
                                .labelsHidden()
                                .focused($focusedField, equals: .host)
                            Text(":")
                                .foregroundStyle(.secondary)
                            TextField("", value: $editedTunnel.port, format: .number.grouping(.never))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 70)
                                .labelsHidden()
                                .focused($focusedField, equals: .port)
                        }
                    }

                    TextField("Identity File (optional)", text: Binding(
                        get: { editedTunnel.identityFile ?? "" },
                        set: { editedTunnel.identityFile = $0.isEmpty ? nil : $0 }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .identityFile)

                    Text("e.g., ~/.ssh/id_rsa")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DisclosureGroup(isExpanded: $showExtraOptions) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("e.g. -o ConnectTimeout=5", text: Binding(
                            get: { editedTunnel.extraOptions ?? "" },
                            set: { editedTunnel.extraOptions = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .extraOptions)
                        .help("Appended to the ssh command as-is, before the host. Split on spaces, so quoted values containing spaces won't survive.")

                        Text("ssh flags the UI doesn't cover, space-separated, e.g. -o ConnectTimeout=5 -o Foo=bar.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                } label: {
                    Text("Extra SSH options")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation { showExtraOptions.toggle() } }
                }

                DisclosureGroup(isExpanded: $showJumpHost) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("e.g. bastion.example.com", text: Binding(
                            get: { editedTunnel.proxyJump ?? "" },
                            set: { editedTunnel.proxyJump = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .proxyJump)
                        .help("Adds -J <value>. Reaches the host through one or more bastion hosts, replacing a manual multi-hop ssh.")

                        Text("Optional — routes the login through a bastion to reach the host. Only a login path, not the data flow; -L/-R targets still resolve from the final host. A jump-host-specific key/user goes in ~/.ssh/config. Format: user@host[:port][,user@host2…]")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                } label: {
                    // Make the whole label row toggle, not just the chevron —
                    // DisclosureGroup only wires the triangle up by default on macOS.
                    Text("Jump host")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation { showJumpHost.toggle() } }
                }
            } header: {
                Text("SSH Connection")
            }

            Section {
                ForEach($editedTunnel.portMappings) { $mapping in
                    PortMappingEditor(
                        mapping: $mapping,
                        focusedField: $focusedField,
                        canRemove: editedTunnel.portMappings.count > 1,
                        onRemove: { removeMapping(mapping.id) }
                    )
                }

                Button {
                    editedTunnel.portMappings.append(PortMapping(
                        localPort: nextLocalPort(),
                        remotePort: nextLocalPort()
                    ))
                } label: {
                    Label("Add Port Mapping", systemImage: "plus")
                }

                ForEach(portConflicts, id: \.port) { conflict in
                    Label(
                        "Local port \(String(conflict.port)) is also used by \(conflict.names.joined(separator: ", ")). Only one tunnel can bind a port at a time.",
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.orange)
                    .font(.caption)
                }
            } header: {
                Text("Port Forwarding")
            } footer: {
                Text("Each mapping adds a -L (local forward), -R (remote forward), or -D (SOCKS proxy) flag to the SSH command.")
            }

            Section {
                Toggle("Auto-connect on launch", isOn: $editedTunnel.autoConnect)
            } header: {
                Text("Options")
            }

            Section {
                DisclosureGroup(isExpanded: $showMore) {
            // Collapsed advanced controls are not part of a selection update.
            // Building them on every click reconstructed the whole form.
            if showMore {
            Section {
                LabeledContent("Connect Timeout") {
                    HStack(spacing: 4) {
                        TextField("Connect Timeout", text: Binding(
                            get: { editedTunnel.connectTimeout.map(String.init) ?? "" },
                            set: { editedTunnel.connectTimeout = Int($0) }
                        ), prompt: Text("off"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(width: 70)
                        .focused($focusedField, equals: .connectTimeout)
                        .help("Seconds ssh waits to establish the connection before giving up. Blank = wait indefinitely.")
                        Text("sec").foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Alive Interval") {
                    HStack(spacing: 4) {
                        TextField("Alive Interval", text: Binding(
                            get: { editedTunnel.serverAliveInterval.map(String.init) ?? "" },
                            set: { editedTunnel.serverAliveInterval = Int($0) }
                        ), prompt: Text("\(Tunnel.defaultServerAliveInterval)"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .frame(width: 70)
                        .focused($focusedField, equals: .aliveInterval)
                        .help("Seconds between keepalive probes that detect a dead connection. Blank uses the default (\(Tunnel.defaultServerAliveInterval)).")
                        Text("sec").foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Alive Count Max") {
                    TextField("Alive Count Max", text: Binding(
                        get: { editedTunnel.serverAliveCountMax.map(String.init) ?? "" },
                        set: { editedTunnel.serverAliveCountMax = Int($0) }
                    ), prompt: Text("\(Tunnel.defaultServerAliveCountMax)"))
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
                    .frame(width: 70)
                    .focused($focusedField, equals: .aliveCountMax)
                    .help("Drop the connection after this many missed keepalive probes. Blank uses the default (\(Tunnel.defaultServerAliveCountMax)).")
                }
            } header: {
                Text("Connection Resilience")
            } footer: {
                Text("A blank field uses its placeholder default; hover a field for what it does. Connect Timeout is off unless set.")
            }

            Section {
                Toggle("Compression", isOn: $editedTunnel.compression)
                    .help("Compress the data stream (-C). Can help on slow links; costs CPU.")

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Survive brief network drops", isOn: $editedTunnel.disableTCPKeepAlive)
                        .help("Sets TCPKeepAlive=no, so a short outage doesn't tear the connection down at the TCP layer; the Alive Interval probes above handle liveness instead.")
                    Text("Keeps the tunnel up through short outages instead of dropping immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Skip host key check", isOn: $editedTunnel.skipHostKeyCheck)
                        .help("Sets StrictHostKeyChecking=no and UserKnownHostsFile=/dev/null.")
                    Text("For hosts recreated on the same address. Disables protection against a changed/spoofed host — use only on trusted networks.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DisclosureGroup(isExpanded: $showLocalCommand) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("e.g. open http://localhost:8080", text: Binding(
                            get: { editedTunnel.localCommand ?? "" },
                            set: { editedTunnel.localCommand = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .localCommand)
                        .help("Adds -o PermitLocalCommand=yes -o LocalCommand=<value>. ssh waits for the command to finish before serving the tunnel, so end long-running commands with &.")

                        Text("Runs on this Mac through your shell each time the tunnel connects, including auto-reconnects.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                } label: {
                    Text("Run command on connect")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation { showLocalCommand.toggle() } }
                }

                DisclosureGroup(isExpanded: $showControlPath) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("e.g. ~/.ssh/master-myhost.sock", text: Binding(
                            get: { editedTunnel.controlPath ?? "" },
                            set: { editedTunnel.controlPath = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .controlPath)
                        .help("Sets -o ControlPath=<value>. The forward attaches to the master connection behind this socket instead of authenticating itself. The app never creates a master; without a live one, connecting fails with a visible reason.")

                        Text("For servers needing an interactive login (password, TOTP, Duo) the app can't answer: log in once in a terminal with  ssh -M -S <this path> -fN <host>  and answer the prompts there. While that master lives, this tunnel connects and auto-reconnects through it with no prompts; when it dies, reconnect it in the terminal.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                } label: {
                    Text("Reuse existing SSH connection")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation { showControlPath.toggle() } }
                }

                DisclosureGroup(isExpanded: $showCustomCommand) {
                    VStack(alignment: .leading, spacing: 4) {
                        TextField("e.g. /opt/homebrew/bin/tsh ssh", text: Binding(
                            get: { editedTunnel.customCommand ?? "" },
                            set: { editedTunnel.customCommand = $0.isEmpty ? nil : $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedField, equals: .customCommand)
                        .help("Replaces /usr/bin/ssh. First word is the executable, the rest lead the arguments. Only -N, the port forwards, Extra SSH options, and the host are passed — identity, port, and the app's OpenSSH -o options are skipped, since a non-OpenSSH client may reject them.")

                        Text("Runs this instead of /usr/bin/ssh — any client that accepts OpenSSH-style -N/-L/-R/-D flags works (Teleport's tsh ssh, cloud CLI ssh wrappers, …). Passes only -N, the forwards, Extra SSH options, and the host — add anything else your command supports to Extra SSH options. Auth prompts can't be answered here, so log in (e.g. tsh login) in a terminal first.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 2)
                } label: {
                    Text("Custom SSH command")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { withAnimation { showCustomCommand.toggle() } }
                }

            } header: {
                Text("Advanced")
            }
            }
            } label: {
                Text("More options")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation { showMore.toggle() } }
            }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 8)
        .padding(.vertical, 16)
        .contentShape(Rectangle())
        .onTapGesture {
            focusedField = nil
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save") {
                    saveChanges()
                }
                .disabled(!hasChanges)
            }
        }
        .onAppear {
            loadedEpoch = tunnelManager.configurationEpoch
        }
        .onChange(of: tunnel.id) { _, _ in
            // `tunnel` is already the newly selected one. `editedTunnel` is
            // still the previous draft. Compare it with the saved copy: a
            // plain click must not encode tunnels.json or restart ssh.
            // A save of this same tunnel does not change the id, so it does
            // not land here and cannot wipe an edit made right after a blur.
            if tunnelManager.configurationEpoch == loadedEpoch,
               editedTunnel.id != tunnel.id,
               let stored = tunnelManager.tunnels.first(where: { $0.id == editedTunnel.id }),
               editedTunnel != stored {
                tunnelManager.updateTunnel(editedTunnel)
            }
            loadedEpoch = tunnelManager.configurationEpoch
            adopt(tunnel, allowSave: true)
        }
        .onChange(of: tunnelManager.configurationEpoch) { _, epoch in
            // Import replaced the saved tunnel under this editor. Drop the
            // draft; writing it back would undo the file the user just chose.
            guard epoch != loadedEpoch else { return }
            loadedEpoch = epoch
            guard editedTunnel.id == tunnel.id else { return }
            adopt(tunnel, allowSave: false)
        }
        .onChange(of: focusedField) { oldValue, newValue in
            // Ids differ while a sidebar click is loading the next tunnel.
            // Saving then would write this draft onto the wrong tunnel.
            guard oldValue != nil, newValue != oldValue, hasChanges else { return }
            guard editedTunnel.id == tunnel.id else { return }
            saveChanges()
        }
        .task(id: wantsNetworkService) {
            guard wantsNetworkService else { return }
            activeNetworkService = await ActiveNetworkService.cached()
        }
    }

    private func removeMapping(_ id: UUID) {
        editedTunnel.portMappings.removeAll { $0.id == id }
        // Persist right away so the sidebar and menu-bar summaries reflect the
        // removal — a structural change shouldn't wait for a field blur to save.
        saveChanges()
    }

    private func nextLocalPort() -> Int {
        let usedPorts = Set(editedTunnel.portMappings.map(\.localPort))
        var port = (editedTunnel.portMappings.map(\.localPort).max() ?? 8079) + 1
        while usedPorts.contains(port) {
            port += 1
        }
        return port
    }

    /// Load `loaded` into the form. Resigning focus can commit a text field
    /// after the swap; the async pass puts the loaded values back.
    private func adopt(_ loaded: Tunnel, allowSave: Bool) {
        if !allowSave { suppressSave = true }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            // Resign first so a focused field commits into the previous
            // draft. A commit that arrives after the swap would paint the
            // previous tunnel's text into this one; the async pass below
            // puts the loaded values back.
            focusedField = nil
            editedTunnel = loaded
            showJumpHost = !(loaded.proxyJump ?? "").isEmpty
            showExtraOptions = !(loaded.extraOptions ?? "").isEmpty
            showLocalCommand = !(loaded.localCommand ?? "").isEmpty
            showCustomCommand = !(loaded.customCommand ?? "").isEmpty
            showControlPath = !(loaded.controlPath ?? "").isEmpty
            showMore = Self.needsMore(loaded)
        }
        DispatchQueue.main.async {
            if editedTunnel.id == loaded.id, editedTunnel != loaded {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    editedTunnel = loaded
                }
            }
            if !allowSave { suppressSave = false }
        }
    }

    private func saveChanges() {
        guard !suppressSave else { return }
        guard tunnelManager.configurationEpoch == loadedEpoch else { return }
        tunnelManager.updateTunnel(editedTunnel)
    }

    private func sshCommand(for tunnel: Tunnel) -> String {
        // Custom command mode mirrors TunnelManager: only -N, the forwards,
        // extra options, and the host — none of the OpenSSH-specific flags.
        if let custom = tunnel.customCommand?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            var cmd = "\(custom) -N"
            for mapping in tunnel.portMappings {
                switch mapping.forward {
                case .local:
                    cmd += " -L \(mapping.localHost):\(mapping.localPort):\(mapping.remoteHost):\(mapping.remotePort)"
                case .remote:
                    cmd += " -R \(mapping.remoteHost):\(mapping.remotePort):\(mapping.localHost):\(mapping.localPort)"
                case .dynamic:
                    cmd += " -D \(mapping.localHost):\(mapping.localPort)"
                }
            }
            if let extra = tunnel.extraOptions?.trimmingCharacters(in: .whitespaces), !extra.isEmpty {
                cmd += " \(extra)"
            }
            cmd += " \(tunnel.host)"
            return cmd
        }

        var cmd = "ssh -N"
        for mapping in tunnel.portMappings {
            switch mapping.forward {
            case .local:
                cmd += " -L \(mapping.localHost):\(mapping.localPort):\(mapping.remoteHost):\(mapping.remotePort)"
            case .remote:
                cmd += " -R \(mapping.remoteHost):\(mapping.remotePort):\(mapping.localHost):\(mapping.localPort)"
            case .dynamic:
                cmd += " -D \(mapping.localHost):\(mapping.localPort)"
            }
        }
        // Neutralize login-oriented alias directives so this command is safe to
        // copy/paste for a forward (mirrors how the app launches the tunnel).
        cmd += " -o RequestTTY=no -o RemoteCommand=none -o ControlMaster=no"
        if let controlPath = tunnel.controlPath?.trimmingCharacters(in: .whitespaces), !controlPath.isEmpty {
            cmd += " -o ControlPath=\(controlPath)"
        } else {
            cmd += " -o ControlPath=none"
        }
        cmd += " -o ServerAliveInterval=\(tunnel.serverAliveInterval ?? Tunnel.defaultServerAliveInterval)"
        cmd += " -o ServerAliveCountMax=\(tunnel.serverAliveCountMax ?? Tunnel.defaultServerAliveCountMax)"
        cmd += " -o ConnectionAttempts=2 -o BatchMode=yes"
        if let connectTimeout = tunnel.connectTimeout {
            cmd += " -o ConnectTimeout=\(connectTimeout)"
        }
        if tunnel.compression {
            cmd += " -C"
        }
        if tunnel.disableTCPKeepAlive {
            cmd += " -o TCPKeepAlive=no"
        }
        if tunnel.skipHostKeyCheck {
            cmd += " -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
        }
        if let proxyJump = tunnel.proxyJump?.trimmingCharacters(in: .whitespaces), !proxyJump.isEmpty {
            cmd += " -J \(proxyJump)"
        }
        // Host mode passes -p (non-default port only) and -i; alias mode lets
        // ~/.ssh/config supply both. (issue #10)
        if !tunnel.useAlias {
            if tunnel.port != 22 {
                cmd += " -p \(tunnel.port)"
            }
            if let identityFile = tunnel.identityFile, !identityFile.isEmpty {
                cmd += " -i \(identityFile) -o IdentitiesOnly=yes"
            }
        }
        if let extra = tunnel.extraOptions?.trimmingCharacters(in: .whitespaces), !extra.isEmpty {
            cmd += " \(extra)"
        }
        if let localCommand = tunnel.localCommand?.trimmingCharacters(in: .whitespacesAndNewlines),
           !localCommand.isEmpty {
            // Single-quote so the copy-pasted command survives the shell;
            // embedded single quotes become the standard '\'' dance.
            let quoted = localCommand.replacingOccurrences(of: "'", with: "'\\''")
            cmd += " -o PermitLocalCommand=yes -o 'LocalCommand=\(quoted)'"
        }
        cmd += " \(tunnel.host)"
        return cmd
    }

}

/// `route` and `networksetup` are the slow part of opening a SOCKS tunnel's
/// detail. The service name does not depend on which sidebar row is selected,
/// so the processes run once per launch and every later click reuses the name.
@MainActor
private enum ActiveNetworkService {
    private static var resolved = false
    private static var value: String?

    static func cached() async -> String? {
        if resolved { return value }
        let detected = await Task.detached {
            NetworkServiceDetector.activeService()
        }.value
        if !resolved {
            value = detected
            resolved = true
        }
        return value
    }
}

/// Read-only lookup of the network service that currently holds the default
/// route, used only to fill in the service name in the copy-paste system-proxy
/// commands. Never modifies any setting.
private enum NetworkServiceDetector {
    static func activeService() -> String? {
        guard let route = run("/sbin/route", ["-n", "get", "default"]),
              let interfaceLine = route.components(separatedBy: "\n")
                  .first(where: { $0.contains("interface:") }),
              let device = interfaceLine.split(separator: ":").last
                  .map({ $0.trimmingCharacters(in: .whitespaces) }),
              !device.isEmpty,
              let order = run("/usr/sbin/networksetup", ["-listnetworkserviceorder"])
        else { return nil }

        // networksetup pairs a name line "(1) Wi-Fi" with a device line
        // "(Hardware Port: Wi-Fi, Device: en0)" — take the name line above
        // the line matching the default route's device.
        let lines = order.components(separatedBy: "\n")
        for (index, line) in lines.enumerated()
        where index > 0 && line.contains("Device: \(device))") {
            let nameLine = lines[index - 1]
            if let parenEnd = nameLine.range(of: ") ") {
                return String(nameLine[parenEnd.upperBound...])
            }
        }
        // Default route on a non-service interface, e.g. a VPN's utun.
        return nil
    }

    private static func run(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

@MainActor
private struct SSHConfigAliasPicker: View {
    @Environment(\.uiLanguage) private var uiLanguage
    @Binding var selectedAlias: String
    @Binding var isPresented: Bool
    @State private var aliases: [String] = []

    var body: some View {
        let _ = uiLanguage
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Aliases in ~/.ssh/config")
                    .font(.headline)

                Spacer()

                Button {
                    refreshAliases()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Refresh aliases")
            }

            if aliases.isEmpty {
                Text("No aliases found in ~/.ssh/config")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(aliases, id: \.self) { alias in
                            Button(alias) {
                                selectedAlias = alias
                                isPresented = false
                            }
                            .buttonStyle(.plain)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                    }
                }
                .frame(height: listHeight)
            }
        }
        .padding()
        .frame(width: 260)
        .onAppear(perform: refreshAliases)
    }

    private func refreshAliases() {
        aliases = SSHConfigAliasScanner.aliases()
    }

    private var listHeight: CGFloat {
        min(max(CGFloat(aliases.count) * 30, 30), 240)
    }
}

@MainActor
struct PortMappingEditor: View {
    @Environment(\.uiLanguage) private var uiLanguage
    @Binding var mapping: PortMapping
    @FocusState.Binding var focusedField: TunnelDetailView.Field?
    let canRemove: Bool
    let onRemove: () -> Void

    var body: some View {
        let _ = uiLanguage
        VStack(alignment: .leading, spacing: 8) {
            Picker("Type", selection: $mapping.forward) {
                Text("Local Forward").tag(ForwardType.local)
                Text("Remote Forward").tag(ForwardType.remote)
                Text("SOCKS Proxy").tag(ForwardType.dynamic)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            LabeledContent(mapping.forward == .dynamic ? "Listen" : "Local") {
                HStack(spacing: 4) {
                    TextField("Host", text: $mapping.localHost)
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                        .focused($focusedField, equals: .mappingLocalHost(mapping.id))
                    Text(":")
                        .foregroundStyle(.secondary)
                    TextField("", value: $mapping.localPort, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .labelsHidden()
                        .focused($focusedField, equals: .mappingLocalPort(mapping.id))
                }
            }

            switch mapping.forward {
            case .local, .remote:
                LabeledContent("Remote") {
                    HStack(spacing: 4) {
                        TextField("Host", text: $mapping.remoteHost)
                            .textFieldStyle(.roundedBorder)
                            .labelsHidden()
                            .focused($focusedField, equals: .mappingRemoteHost(mapping.id))
                        Text(":")
                            .foregroundStyle(.secondary)
                        TextField("", value: $mapping.remotePort, format: .number.grouping(.never))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 70)
                            .labelsHidden()
                            .focused($focusedField, equals: .mappingRemotePort(mapping.id))
                    }
                }
                if mapping.forward == .remote {
                    Text("Reverse of a local forward: the server listens on the Remote address and sends connections back to the Local port on this Mac. Set the Remote host to 0.0.0.0 (and enable GatewayPorts on the server) to accept connections from beyond the server itself.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            case .dynamic:
                Text("SOCKS5 proxy — point your app or system proxy at this address.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if canRemove {
                Button("Remove", role: .destructive) {
                    onRemove()
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 4)
    }
}

@MainActor
struct UsageRow: View {
    @Environment(\.uiLanguage) private var uiLanguage
    let label: String
    let value: String
    @State private var copied = false

    var body: some View {
        let _ = uiLanguage
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        copied = false
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(copied ? .green : .secondary)
                .help("Copy to clipboard")
            }

            Text(value)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
    }
}

#Preview {
    TunnelDetailView(tunnel: Tunnel(
        name: "Test Tunnel",
        host: "user@example.com",
        port: 22,
        portMappings: [
            PortMapping(localPort: 8080, remotePort: 8080),
            PortMapping(localPort: 5432, remotePort: 5432)
        ]
    ))
    .environment(TunnelManager())
    .environment(AppSettings())
    .frame(width: 500, height: 700)
}
