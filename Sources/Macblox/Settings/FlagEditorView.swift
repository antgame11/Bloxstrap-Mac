import MacbloxCore
import SwiftUI

/// The table of one profile's flags.
struct FlagEditorView: View {
    let model: AppModel

    private enum Sheet: String, Identifiable {
        case addFlag, importJSON
        var id: String { rawValue }
    }

    private struct Row: Identifiable {
        let id: String
        let flag: EditorFlag
    }

    @State private var profiles: [FlagProfile] = []
    @State private var profile: FlagProfile?
    @State private var selection = Set<String>()
    @State private var query = ""
    @State private var sheet: Sheet?
    @State private var newFlagName = ""
    @State private var newFlagValue = ""
    @State private var json = ""
    @State private var importError: String?
    @State private var namingProfile = false
    @State private var profileName = ""
    @State private var editingGames = false
    @State private var games = ""

    private var rows: [Row] {
        let q = query.lowercased()
        return (profile?.flags ?? [])
            .filter { q.isEmpty || $0.flag.lowercased().contains(q) }
            .sorted { a, b in
                let first = a.flag.lowercased(), second = b.flag.lowercased()
                if !q.isEmpty, first.hasPrefix(q) != second.hasPrefix(q) { return first.hasPrefix(q) }
                return first < second
            }
            .map { Row(id: $0.flag, flag: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Fast Flag Editor")
                .font(.system(size: 28, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            InfoBanner(title: "Be careful",
                       message: "Fast flags are used by Roblox engineers; don't paste anything you don't understand. Flags that aren't allowlisted have no effect.")
            toolbar
            profileBar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search flags", text: $query).textFieldStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .card()
            table
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.quaternary) }
        }
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .onAppear { load() }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .addFlag: addFlagSheet
            case .importJSON: importSheet
            }
        }
        .alert("New profile", isPresented: $namingProfile) {
            TextField("Profile name", text: $profileName)
            Button("Create", action: createProfile)
            Button("Cancel", role: .cancel) {}
        }
        .alert("Games", isPresented: $editingGames) {
            TextField("12345, 67890", text: $games)
            Button("Save", action: saveGames)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Place IDs this profile applies to, separated by commas.")
        }
    }

    private var profileBar: some View {
            HStack {
                Picker("Profile", selection: Binding {
                    profile?.name ?? ""
                } set: { name in
                    model.attempt("Couldn't select the profile") { try model.profiles.select(name) }
                    load(select: name)
                }) {
                    ForEach(profiles, id: \.name) { Text($0.name).tag($0.name) }
                }
                .fixedSize()
                .disabled(profiles.isEmpty)
                if let profile {
                    Picker("Applies to", selection: Binding {
                        profile.type
                    } set: { type in
                        update { $0.type = type }
                    }) {
                        Text("All games").tag(FlagProfile.Kind.default)
                        Text("Specific games").tag(FlagProfile.Kind.game)
                    }
                    .fixedSize()
                    if profile.type == .game {
                        Button("Games…") {
                            games = (profile.games ?? []).joined(separator: ", ")
                            editingGames = true
                        }
                    }
                }
                Spacer()
                Menu {
                    Button("New Profile…") {
                        profileName = ""
                        namingProfile = true
                    }
                    Button("Import Profile…", action: importProfile)
                    if profile != nil {
                        Button("Export Profile…", action: exportProfile)
                        Divider()
                        Button("Delete Profile…", role: .destructive) { Task { await deleteProfile() } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Profile actions")
            }
    }

    private var table: some View {
        Table(rows, selection: $selection) {
            TableColumn("On") { row in
                Toggle("Enable \(row.id)", isOn: Binding {
                    row.flag.enabled
                } set: { enabled in
                    change(row.id) { $0.enabled = enabled }
                })
                .toggleStyle(.checkbox)
                .labelsHidden()
            }
            .width(28)
            TableColumn("Name") { row in
                CommitField(text: row.flag.flag) { rename(row.id, to: $0) }
            }
            .width(min: 180, ideal: 300)
            TableColumn("Value") { row in
                CommitField(text: row.flag.value.plainDescription) { text in
                    change(row.id) { $0.value = Self.value(from: text) }
                }
            }
            .width(min: 80, ideal: 140)
            TableColumn("Status") { row in
                let allowed = FastFlags.allowed.contains(row.id)
                Text(allowed ? "Allowed" : "Blocked").foregroundStyle(allowed ? .green : .orange)
            }
            .width(64)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty {
                Button("Copy as JSON") { copy(ids) }
                Button("Enable") { setEnabled(ids, true) }
                Button("Disable") { setEnabled(ids, false) }
                Divider()
                Button("Delete", role: .destructive) { delete(ids) }
            }
        }
        .onDeleteCommand { delete(selection) }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(
                    profile == nil ? "No Profile" : query.isEmpty ? "No Flags" : "No Matches",
                    systemImage: "flag.slash",
                    description: Text(profile == nil ? "Create one from the profile menu." : query.isEmpty ? "Add a flag or import JSON." : "No flags match your search."))
            }
        }
    }

    private var toolbar: some View {
        HStack {
            Button {
                model.path = []
            } label: {
                Label("Back", systemImage: "chevron.backward")
            }
            Group {
                Button {
                    newFlagName = ""
                    newFlagValue = ""
                    sheet = .addFlag
                } label: {
                    Label("Add New", systemImage: "plus")
                }
                Button(role: .destructive) {
                    delete(selection)
                } label: {
                    Label("Delete Selected", systemImage: "trash")
                }
                .disabled(selection.isEmpty)
                Button("Import JSON…") {
                    json = ""
                    importError = nil
                    sheet = .importJSON
                }
                Button("Copy JSON") { copy(Set(rows.map(\.id))) }
            }
            .disabled(profile == nil)
            Spacer()
        }
        .glassButton()
        .controlSize(.large)
    }

    private var addFlagSheet: some View {
        let name = newFlagName.trimmingCharacters(in: .whitespaces)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Add Fast Flag").font(.headline)
            TextField("Flag name", text: $newFlagName)
            TextField("Value", text: $newFlagValue)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    let flag = EditorFlag(flag: name, value: Self.value(from: newFlagValue))
                    update {
                        $0.flags.removeAll { $0.flag == name }
                        $0.flags.append(flag)
                    }
                    sheet = nil
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!EditorFlag.isValidName(name))
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(20)
        .frame(width: 420)
    }

    private var importSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import JSON").font(.headline)
            Text("Paste a JSON object of flags. Flags that already exist are replaced.").foregroundStyle(.secondary)
            TextEditor(text: $json)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .frame(height: 200)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
                .accessibilityLabel("Flags JSON")
            if let importError {
                Text(importError).foregroundStyle(.red).font(.subheadline)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Import", action: importJSON)
                    .keyboardShortcut(.defaultAction)
                    .disabled(json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    // MARK: - Flags

    /// Typed values keep their JSON type: true, 12 and text are all understood.
    private static func value(from text: String) -> JSONValue {
        switch text.lowercased() {
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "null": return .null
        default: return Int(text).map(JSONValue.int) ?? .string(text)
        }
    }

    private func load(select name: String? = nil) {
        profiles = model.profiles.all()
        profile = name.flatMap { n in profiles.first { $0.name == n } } ?? model.profiles.selectedProfile(among: profiles)
        selection = []
    }

    private func update(_ change: (inout FlagProfile) -> Void) {
        guard var copy = profile else { return }
        change(&copy)
        model.attempt("Couldn't save the profile") { try model.profiles.save(copy) }
        profile = copy
        if let index = profiles.firstIndex(where: { $0.name == copy.name }) { profiles[index] = copy }
    }

    private func change(_ name: String, _ edit: (inout EditorFlag) -> Void) {
        update { profile in
            if let index = profile.flags.firstIndex(where: { $0.flag == name }) { edit(&profile.flags[index]) }
        }
    }

    private func rename(_ old: String, to text: String) {
        let name = text.trimmingCharacters(in: .whitespaces)
        guard name != old else { return }
        guard EditorFlag.isValidName(name), profile?.flags.contains(where: { $0.flag == name }) == false else {
            model.show("Invalid name", "Names must be unique, using letters, numbers, _ and ;.",
                       symbol: "exclamationmark.triangle.fill", color: .orange)
            return
        }
        change(old) { $0.flag = name }
    }

    private func setEnabled(_ ids: Set<String>, _ enabled: Bool) {
        update { profile in
            for index in profile.flags.indices where ids.contains(profile.flags[index].flag) {
                profile.flags[index].enabled = enabled
            }
        }
    }

    private func delete(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        update { $0.flags.removeAll { ids.contains($0.flag) } }
        selection = []
    }

    private func copy(_ ids: Set<String>) {
        let chosen = (profile?.flags ?? []).filter { ids.contains($0.flag) }
        let map = Dictionary(chosen.map { ($0.flag, $0.value) }, uniquingKeysWith: { _, b in b })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(map) else { return }
        copyToClipboard(String(decoding: data, as: UTF8.self))
        model.show("Copied \(map.count) flag(s)")
    }

    private func importJSON() {
        do {
            let parsed = try LenientJSON.parseObject(json)
            let valid = parsed.filter { EditorFlag.isValidName($0.0) }
            let names = Set(valid.map(\.0))
            update {
                $0.flags.removeAll { names.contains($0.flag) }
                $0.flags += valid.map { EditorFlag(flag: $0.0, value: $0.1) }
            }
            sheet = nil
            let skipped = parsed.count - valid.count
            model.show("Imported \(valid.count) flag(s)", skipped > 0 ? "\(skipped) had invalid names and were skipped." : nil)
        } catch {
            importError = error.localizedDescription
        }
    }

    // MARK: - Profiles

    private func createProfile() {
        let name = profileName
        model.attempt("Couldn't create the profile") {
            try model.profiles.create(FlagProfile(name: name))
            try model.profiles.select(name)
        }
        load(select: name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func saveGames() {
        var seen = Set<String>()
        let ids = games.split(whereSeparator: { !$0.isNumber }).map(String.init).filter { seen.insert($0).inserted }
        update { $0.games = ids }
    }

    private func exportProfile() {
        guard let profile, let destination = FilePanel.save("Export profile", name: "\(FlagProfileStore.identifier(for: profile.name)).json") else { return }
        model.attempt("Couldn't export the profile") {
            try JSONFile.write(profile, to: destination)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        }
    }

    private func importProfile() {
        guard let url = FilePanel.open("Choose a profile file", types: ["json"]) else { return }
        var imported: String?
        model.attempt("Couldn't import the profile") {
            let profile = try model.profiles.importProfile(from: url)
            try model.profiles.select(profile.name)
            imported = profile.name
        }
        load(select: imported)
    }

    private func deleteProfile() async {
        guard let profile, await Dialog.confirm("Delete “\(profile.name)”?", "This permanently deletes the profile.",
                                                action: "Delete", destructive: true) else { return }
        model.attempt("Couldn't delete the profile") { try model.profiles.delete(named: profile.name) }
        load()
    }
}

/// A table cell that saves when editing ends.
private struct CommitField: View {
    let text: String
    let commit: (String) -> Void

    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(.body, design: .monospaced))
            .focused($focused)
            .onAppear { draft = text }
            .onChange(of: text) { _, new in draft = new }
            .onSubmit(apply)
            .onChange(of: focused) { _, isFocused in
                if !isFocused { apply() }
            }
    }

    private func apply() {
        guard draft != text else { return }
        commit(draft)
        // A rejected edit falls back to the saved value.
        DispatchQueue.main.async { draft = text }
    }
}
