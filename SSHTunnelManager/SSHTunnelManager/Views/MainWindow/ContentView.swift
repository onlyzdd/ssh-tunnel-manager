import SwiftUI
import ServiceManagement
import os

private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "SSHTunnelManager",
    category: "ContentView"
)

@MainActor
struct ContentView: View, AppLocalized {
    @Environment(TunnelManager.self) private var tunnelManager
    @Environment(AppSettings.self) var settings
    @State private var selectedID: UUID?
    @State private var showPreferences = false

    private var selectedItem: SidebarItem? {
        guard let id = selectedID else { return nil }
        return tunnelManager.items.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            appearanceBar

            NavigationSplitView {
                sidebar
            } detail: {
                detail
            }
        }
        .preferredColorScheme(settings.theme.colorScheme)
    }

    /// Language and theme sit above the tunnel list so either switch is one click
    /// and the window updates before the popover or a relaunch.
    private var appearanceBar: some View {
        HStack(spacing: 12) {
            Text(t("SSH Tunnel Manager"))
                .font(.headline)

            Spacer(minLength: 16)

            Picker(t("Language"), selection: Bindable(settings).language) {
                ForEach(AppLanguage.allCases) { language in
                    Text(language.controlTitle).tag(language)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 168)
            .labelsHidden()
            .accessibilityLabel(t("Language"))

            Picker(t("Theme"), selection: Bindable(settings).theme) {
                Text(t("Light")).tag(AppTheme.light)
                Text(t("Dark")).tag(AppTheme.dark)
            }
            .pickerStyle(.segmented)
            .frame(width: 148)
            .labelsHidden()
            .accessibilityLabel(t("Theme"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            TunnelListView(selection: $selectedID)

            Divider()

            if let item = selectedItem {
                HStack(spacing: 12) {
                    Button {
                        tunnelManager.moveItemUp(id: item.id)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .disabled(!tunnelManager.canMoveUp(id: item.id))
                    .help(t("Move Up"))

                    Button {
                        tunnelManager.moveItemDown(id: item.id)
                    } label: {
                        Image(systemName: "arrow.down")
                    }
                    .disabled(!tunnelManager.canMoveDown(id: item.id))
                    .help(t("Move Down"))

                    Divider()
                        .frame(height: 16)

                    if case .tunnel(let tunnel) = item {
                        Button {
                            let clone = tunnelManager.cloneTunnel(tunnel)
                            selectedID = clone.id
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help(t("Clone"))
                    }

                    Spacer()

                    Button(role: .destructive) {
                        deleteSelected(item)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help(t("Delete"))
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()
            }

            HStack {
                Button {
                    showPreferences.toggle()
                } label: {
                    Label(t("Preferences"), systemImage: "gearshape")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $showPreferences, arrowEdge: .bottom) {
                    AppPreferencesView()
                        .preferredColorScheme(settings.theme.colorScheme)
                }

                Spacer()

                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text(t("v\(version)"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
    }

    @ViewBuilder
    private var detail: some View {
        if let item = selectedItem {
            switch item {
            case .tunnel(let tunnel):
                TunnelDetailView(tunnel: tunnel)
            case .divider(let divider):
                DividerDetailView(divider: divider)
                    .id(divider.id)
            }
        } else {
            ContentUnavailableView {
                Label(t("Nothing Selected"), systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text(t("Select a tunnel or divider from the sidebar, or create a new one."))
            } actions: {
                Button(t("Add Tunnel")) {
                    addTunnel()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func addTunnel() {
        tunnelManager.addTunnel(name: t("New Tunnel"))
        selectedID = tunnelManager.tunnels.last?.id
    }

    private func deleteSelected(_ item: SidebarItem) {
        selectedID = nil
        switch item {
        case .tunnel(let tunnel):
            tunnelManager.deleteTunnel(tunnel)
        case .divider(let divider):
            tunnelManager.deleteDivider(divider.id)
        }
    }
}

/// Detail pane for a group divider — a single name field with the same
/// focus/auto-save behavior as the tunnel editor.
@MainActor
struct DividerDetailView: View, AppLocalized {
    let divider: GroupDivider
    @Environment(TunnelManager.self) private var tunnelManager
    @Environment(AppSettings.self) var settings
    @FocusState private var focused: Bool
    @State private var name: String

    init(divider: GroupDivider) {
        self.divider = divider
        self._name = State(initialValue: divider.title)
    }

    var body: some View {
        Form {
            Section {
                TextField(t("Group name"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { save() }
            } header: {
                Text(t("Group"))
            } footer: {
                Text(t("Shown as a divider in the sidebar and as a section with a master toggle in the menu bar. Leave empty for an unnamed divider."))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .onChange(of: focused) { _, isFocused in
            // Auto-save when the field loses focus.
            if !isFocused { save() }
        }
        .onChange(of: divider) { _, newValue in
            // A different divider was selected — load its name.
            name = newValue.title
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(t("Save")) { save() }
                    .disabled(name == divider.title)
            }
        }
    }

    private func save() {
        guard name != divider.title else { return }
        tunnelManager.renameDivider(divider.id, title: name)
    }
}

/// App-level preferences shown in a popover from the sidebar footer, so the
/// always-visible UI stays a single button instead of a row of checkboxes.
@MainActor
struct AppPreferencesView: View, AppLocalized {
    @Environment(AppSettings.self) var settings
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var soundsEnabled = TunnelSound.isEnabled
    @State private var notificationsEnabled = TunnelNotification.isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Preferences"))
                .font(.headline)

            Toggle(t("Launch at Login"), isOn: $launchAtLogin)
                .onChange(of: launchAtLogin) { _, newValue in
                    do {
                        if newValue {
                            try SMAppService.mainApp.register()
                        } else {
                            try SMAppService.mainApp.unregister()
                        }
                    } catch {
                        logger.error("Failed to update login item: \(error.localizedDescription, privacy: .public)")
                        launchAtLogin = !newValue
                    }
                }

            Divider()

            Toggle(t("Play a sound on connect / disconnect"), isOn: $soundsEnabled)
                .onChange(of: soundsEnabled) { _, newValue in
                    TunnelSound.isEnabled = newValue
                }

            Toggle(t("Show a notification on connect / disconnect"), isOn: $notificationsEnabled)
                .onChange(of: notificationsEnabled) { _, newValue in
                    TunnelNotification.isEnabled = newValue
                    if newValue {
                        // Request permission only when the user opts in, not at launch.
                        TunnelNotification.requestAuthorizationIfNeeded()
                    }
                }
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(width: 300, alignment: .leading)
    }
}

#Preview {
    ContentView()
        .environment(TunnelManager())
        .environment(AppSettings())
}
