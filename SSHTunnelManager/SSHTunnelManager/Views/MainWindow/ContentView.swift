import SwiftUI
import ServiceManagement
import os

private let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "SSHTunnelManager",
    category: "ContentView"
)

@MainActor
struct ContentView: View {
    @Environment(TunnelManager.self) private var tunnelManager
    @Environment(AppSettings.self) var settings
    @State private var selectedID: UUID?
    @State private var showPreferences = false

    private var selectedItem: SidebarItem? {
        guard let id = selectedID else { return nil }
        return tunnelManager.items.first { $0.id == id }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .environment(\.uiLanguage, settings.language)
        .environment(\.locale, settings.locale)
        .preferredColorScheme(settings.theme.colorScheme)
        .onAppear { settings.refreshVisibleChrome() }
        .onChange(of: settings.language) { _, _ in
            settings.refreshVisibleChrome()
        }
    }

    /// Stacked under the tunnel list. The window title is the only name,
    /// and each control has its own caption instead of sharing one bar.
    private var appearanceControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Language")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Language", selection: Bindable(settings).language) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.controlTitle).tag(language)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("languagePicker")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Theme")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Theme", selection: Bindable(settings).theme) {
                    Text("Light").tag(AppTheme.light)
                    Text("Dark").tag(AppTheme.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("themePicker")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 4)
    }

    /// List selection is an animated transaction. Applied to the detail form,
    /// that transaction inserts and removes AppKit rows for the whole editor.
    /// Changing the selected item must not animate.
    private var selectionBinding: Binding<UUID?> {
        Binding(
            get: { selectedID },
            set: { setSelection($0) }
        )
    }

    private func setSelection(_ id: UUID?) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            selectedID = id
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            TunnelListView(selection: selectionBinding)

            Divider()

            if let item = selectedItem {
                HStack(spacing: 12) {
                    Button {
                        tunnelManager.moveItemUp(id: item.id)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .disabled(!tunnelManager.canMoveUp(id: item.id))
                    .help("Move Up")

                    Button {
                        tunnelManager.moveItemDown(id: item.id)
                    } label: {
                        Image(systemName: "arrow.down")
                    }
                    .disabled(!tunnelManager.canMoveDown(id: item.id))
                    .help("Move Down")

                    Divider()
                        .frame(height: 16)

                    if case .tunnel(let tunnel) = item {
                        Button {
                            let clone = tunnelManager.cloneTunnel(tunnel)
                            setSelection(clone.id)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("Clone")
                    }

                    Spacer()

                    Button(role: .destructive) {
                        deleteSelected(item)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .help("Delete")
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()
            }

            appearanceControls

            Divider()

            HStack {
                Button {
                    showPreferences.toggle()
                } label: {
                    Label("Preferences", systemImage: "gearshape")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $showPreferences, arrowEdge: .bottom) {
                    AppPreferencesView()
                        .environment(\.uiLanguage, settings.language)
                        .environment(\.locale, settings.locale)
                        .preferredColorScheme(settings.theme.colorScheme)
                }

                Spacer()

                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                    Text("v\(version)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .navigationSplitViewColumnWidth(min: 240, ideal: 260, max: 320)
    }

    @ViewBuilder
    private var detail: some View {
        Group {
            if let item = selectedItem {
                switch item {
                case .tunnel(let tunnel):
                    // One editor for every tunnel. Giving it .id(tunnel.id)
                    // destroyed the form and started a new route/networksetup
                    // task on each click, which did not make selection faster.
                    TunnelDetailView(tunnel: tunnel)
                case .divider(let divider):
                    DividerDetailView(divider: divider)
                }
            } else {
                ContentUnavailableView {
                    Label("Nothing Selected", systemImage: "point.3.connected.trianglepath.dotted")
                } description: {
                    Text("Select a tunnel or divider from the sidebar, or create a new one.")
                } actions: {
                    Button("Add Tunnel") {
                        addTunnel()
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("addTunnelButton")
                }
            }
        }
        .animation(nil, value: selectedID)
    }

    private func addTunnel() {
        tunnelManager.addTunnel(name: AppLanguage.string("New Tunnel"))
        setSelection(tunnelManager.tunnels.last?.id)
    }

    private func deleteSelected(_ item: SidebarItem) {
        setSelection(nil)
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
struct DividerDetailView: View {
    let divider: GroupDivider
    @Environment(TunnelManager.self) private var tunnelManager
    @Environment(\.uiLanguage) private var uiLanguage
    @FocusState private var focused: Bool
    @State private var name: String
    /// Divider the `name` field was loaded from. A sidebar click can move
    /// focus after `divider` already points at the new row.
    @State private var loadedID: UUID

    init(divider: GroupDivider) {
        self.divider = divider
        self._name = State(initialValue: divider.title)
        self._loadedID = State(initialValue: divider.id)
    }

    var body: some View {
        let _ = uiLanguage
        Form {
            Section {
                TextField("Group name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { save() }
            } header: {
                Text("Group")
            } footer: {
                Text("Shown as a divider in the sidebar and as a section with a master toggle in the menu bar. Leave empty for an unnamed divider.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 12)
        .padding(.vertical, 18)
        .onChange(of: focused) { _, isFocused in
            // Auto-save when the field loses focus inside this divider.
            guard !isFocused, loadedID == divider.id, name != divider.title else { return }
            save()
        }
        .onChange(of: divider) { previous, newValue in
            guard previous.id != newValue.id else { return }
            if loadedID == previous.id && name != previous.title {
                tunnelManager.renameDivider(previous.id, title: name)
            }
            let loadedTitle = newValue.title
            name = loadedTitle
            loadedID = newValue.id
            DispatchQueue.main.async {
                guard loadedID == newValue.id, name != loadedTitle else { return }
                name = loadedTitle
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Save") { save() }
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
struct AppPreferencesView: View {
    @Environment(\.uiLanguage) private var uiLanguage
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var soundsEnabled = TunnelSound.isEnabled
    @State private var notificationsEnabled = TunnelNotification.isEnabled

    var body: some View {
        let _ = uiLanguage
        VStack(alignment: .leading, spacing: 12) {
            Text("Preferences")
                .font(.headline)

            Toggle("Launch at Login", isOn: $launchAtLogin)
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

            Toggle("Play a sound on connect / disconnect", isOn: $soundsEnabled)
                .onChange(of: soundsEnabled) { _, newValue in
                    TunnelSound.isEnabled = newValue
                }

            Toggle("Show a notification on connect / disconnect", isOn: $notificationsEnabled)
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
