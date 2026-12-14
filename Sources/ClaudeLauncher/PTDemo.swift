import AppKit
import SwiftUI

/// An explicit, public demo. It exercises local profile files and both copy engines
/// in a disposable workspace; vendor apps, accounts and downloads are never used.
@MainActor final class PTDemoStore: ObservableObject {
    @Published var profiles: [PTProfile] = []
    @Published var message = "Fictional profiles. Launch opens a sample workspace; vendor apps and downloads are simulated."
    @Published var busy = false
    @Published var error: String?
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("PT-Launcher-Demo-" + UUID().uuidString, isDirectory: true)
    private var folders: [UUID: URL] = [:]
    private var windows: [UUID: NSWindow] = [:]
    private var observers: [UUID: NSObjectProtocol] = [:]
    private var stopped = false

    init() {
        do {
            try add("Research", provider: .claude)
            try add("Dev", provider: .codex)
            try add("Writing", provider: .claude)
        } catch { self.error = error.localizedDescription }
    }
    func add(_ name: String, provider: PTProvider) throws {
        let name = try CodexLibraryFiles.validName(name)
        let id = UUID()
        let folder = root.appendingPathComponent("Profiles/\(name)-\(id.uuidString.prefix(6))")
        try CodexLibraryFiles.directory(folder.appendingPathComponent("desktop"))
        try CodexLibraryFiles.directory(folder.appendingPathComponent(provider == .claude ? "code" : "codex"))
        let config = provider == .claude ? "code/settings.json" : "codex/config.toml"
        try CodexLibraryFiles.write(Data((provider == .claude ? "{}\n" : "cli_auth_credentials_store = \"file\"\n").utf8), to: folder.appendingPathComponent(config))
        folders[id] = folder
        profiles.append(.init(profileID: id, provider: provider, name: name, email: "demo@example.test", running: false))
    }
    func open(_ profile: PTProfile) {
        if let window = windows[profile.profileID] { window.makeKeyAndOrderFront(nil); return }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: 350), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "\(profile.name) · PT Demo"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PTDemoWorkspace(profile: profile, folder: folders[profile.profileID]?.path ?? ""))
        windows[profile.profileID] = window
        observers[profile.profileID] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.windowClosed(profile.profileID) }
        }
        setRunning(profile.profileID, true)
        window.center(); window.makeKeyAndOrderFront(nil)
    }
    func close(_ profile: PTProfile) { windows[profile.profileID]?.close(); windowClosed(profile.profileID) }
    private func windowClosed(_ id: UUID) {
        if let observer = observers.removeValue(forKey: id) { NotificationCenter.default.removeObserver(observer) }
        windows.removeValue(forKey: id); setRunning(id, false)
    }
    private func setRunning(_ id: UUID, _ value: Bool) {
        guard let i = profiles.firstIndex(where: { $0.profileID == id }) else { return }
        let p = profiles[i]
        profiles[i] = PTProfile(profileID: id, provider: p.provider, name: p.name, email: p.email, running: value)
    }
    func rename(_ profile: PTProfile, name: String) {
        do {
            let name = try CodexLibraryFiles.validName(name)
            guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
            profiles[i] = .init(profileID: profile.profileID, provider: profile.provider, name: name, email: profile.email, running: profile.running)
            windows[profile.profileID]?.title = "\(name) · PT Demo"
        } catch { self.error = error.localizedDescription }
    }
    func remove(_ profile: PTProfile) { profiles.removeAll { $0.id == profile.id }; message = "Removed from the demo list. Sample files are retained until you leave the demo." }
    func reveal(_ profile: PTProfile) { if let folder = folders[profile.profileID] { NSWorkspace.shared.activateFileViewerSelecting([folder]) } }
    func copy(_ provider: PTProvider) async {
        guard !busy else { return }; busy = true; error = nil
        defer { busy = false }
        do {
            let id = UUID()
            let source = root.appendingPathComponent("Samples/\(id)")
            let destination = root.appendingPathComponent("Profiles/Imported-\(id.uuidString.prefix(6))")
            try CodexLibraryFiles.directory(source)
            message = "Copying fictional \(provider.title) data with the production migration engine…"
            if provider == .claude {
                for directory in ["desktop", "code"] { try CodexLibraryFiles.directory(source.appendingPathComponent(directory)) }
                try CodexLibraryFiles.write(Data("{\"theme\":\"system\"}\n".utf8), to: source.appendingPathComponent("desktop/preferences.json"))
                try CodexLibraryFiles.write(Data("{\"permissions\":{\"allow\":[]}}\n".utf8), to: source.appendingPathComponent("code/settings.json"))
                let items = [ProfileMigration.Item(source: source.appendingPathComponent("desktop"), destinationName: "desktop"), ProfileMigration.Item(source: source.appendingPathComponent("code"), destinationName: "code")]
                _ = try await Task.detached { try ProfileMigration.copyVerified(items: items, destination: destination) { _ in } }.value
                guard try Data(contentsOf: source.appendingPathComponent("code/settings.json")) == Data(contentsOf: destination.appendingPathComponent("code/settings.json")) else { throw LauncherError(message: "Sample copy verification failed.") }
            } else {
                try CodexLibraryFiles.directory(source.appendingPathComponent("sessions"))
                try CodexLibraryFiles.write(Data("cli_auth_credentials_store = \"file\"\n".utf8), to: source.appendingPathComponent("config.toml"))
                try CodexLibraryFiles.write(Data("# Fictional review fixture\nKeep answers concise.\n".utf8), to: source.appendingPathComponent("AGENTS.md"))
                let support = root.appendingPathComponent("_pt/codex")
                _ = try await Task.detached { try CodexProfileMigration.migrate(source: source, destination: destination, support: support) { _ in } }.value
                guard try Data(contentsOf: source.appendingPathComponent("AGENTS.md")) == Data(contentsOf: destination.appendingPathComponent("codex/AGENTS.md")) else { throw LauncherError(message: "Sample copy verification failed.") }
            }
            folders[id] = destination
            profiles.append(.init(profileID: id, provider: provider, name: "Copied \(provider.title)", email: "demo@example.test", running: false))
            message = "\(provider.title) sample copied and verified. The original sample is still in place."
        } catch { self.error = error.localizedDescription }
    }
    func shutdown() {
        guard !stopped else { return }; stopped = true
        for observer in observers.values { NotificationCenter.default.removeObserver(observer) }; observers.removeAll()
        for window in windows.values { window.close() }; windows.removeAll()
        // This unique directory contains only files this demo created.
        try? FileManager.default.removeItem(at: root)
    }
}

struct PTDemoView: View {
    @StateObject private var store = PTDemoStore()
    @Environment(\.dismiss) private var dismiss
    @State private var adding = false
    @State private var started = false
    @State private var editing: PTProfile?
    @State private var name = ""
    @State private var provider: PTProvider = .claude
    #if DESIGN_PREVIEW
    init(started: Bool = false) { _started = State(initialValue: started) }
    #endif
    var body: some View {
        Group {
            if started { workspace } else { PTDemoIntroduction(start: { started = true }, cancel: { dismiss() }) }
        }.onDisappear { store.shutdown() }
    }
    private var workspace: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack { StatusPill(text: "Demo", active: true); Spacer(); Button("Leave demo") { dismiss() }.buttonStyle(LauncherButton()) }
            Text("Explore PT Launcher").font(.system(size: 25, weight: .semibold)).tracking(-0.6)
            Text("Try profiles and real sample-file copies. No accounts or other apps required.").font(.system(size: 12)).foregroundStyle(Palette.dim)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(store.profiles) { profile in
                        PTProfileRow(profile: profile, open: { store.open(profile) }, close: { store.close(profile) }, reveal: { store.reveal(profile) }, rename: { editing = profile }, remove: { store.remove(profile) })
                    }
                }.padding(1)
            }.frame(height: min(max(CGFloat(store.profiles.count) * 68, 90), 330))
            HStack {
                Button("New profile") { adding = true }.buttonStyle(LauncherButton(.primary))
                ForEach(PTProvider.allCases) { p in
                    Button("Copy \(p.title) sample") { Task { await store.copy(p) } }.buttonStyle(LauncherButton())
                }
                Spacer()
                Button("Check updates") { store.message = "Demo: both sample apps are up to date. Real mode checks each vendor’s official release feed." }.buttonStyle(LauncherButton())
            }.disabled(store.busy)
            HStack(alignment: .top, spacing: 9) {
                if store.busy { ProgressView().controlSize(.small) } else { Image(systemName: store.error == nil ? "info.circle" : "exclamationmark.circle") }
                Text(store.error ?? store.message).font(.system(size: 11)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Palette.inset, in: RoundedRectangle(cornerRadius: 10))
        }.padding(26).frame(width: 660).background(PaperBackground()).foregroundStyle(Palette.ink)
            .interactiveDismissDisabled(store.busy)
            .sheet(isPresented: $adding) {
                SheetLayout(eyebrow: "Demo profile", title: "A space of its own.", subtitle: "This profile only contains fictional sample files.") {
                    HStack(spacing: 12) {
                        ForEach(PTProvider.allCases) { choice in
                            Button { provider = choice } label: {
                                HStack(spacing: 12) { PTProviderGlyph(provider: choice).frame(width: 22, height: 30); Text(choice.title); Spacer(); Image(systemName: provider == choice ? "checkmark.circle.fill" : "circle").foregroundStyle(provider == choice ? Palette.accent : Palette.dim) }
                                    .font(.system(size: 12)).padding(15).background(provider == choice ? Palette.accent.opacity(0.08) : Palette.surface, in: RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(provider == choice ? Palette.accent : Palette.line, lineWidth: 0.7))
                            }.buttonStyle(.plain).accessibilityAddTraits(provider == choice ? .isSelected : [])
                        }
                    }
                    TextField("Personal, Work, Studio…", text: $name).textFieldStyle(.roundedBorder)
                    HStack {
                        Button("Cancel") { adding = false }.buttonStyle(LauncherButton()); Spacer()
                        Button("Create profile") { do { try store.add(name, provider: provider); adding = false; name = "" } catch { store.error = error.localizedDescription; adding = false } }.buttonStyle(LauncherButton(.primary)).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
            .sheet(item: $editing) { profile in PTRenameView(profile: profile) { store.rename(profile, name: $0) } }
    }
}

private struct PTDemoWorkspace: View {
    let profile: PTProfile
    let folder: String
    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            StatusPill(text: "Sample workspace", active: true)
            Text(profile.name).font(.system(size: 28, weight: .semibold))
            Text("\(profile.provider.title) profile demonstration").font(.system(size: 15))
            Text("This window demonstrates Open, Focus and Close. In normal mode, these controls target the official app with this profile’s separate folders.").font(.system(size: 12)).foregroundStyle(Palette.dim).lineSpacing(3)
            Text(folder).font(.system(size: 10, design: .monospaced)).foregroundStyle(Palette.dim).textSelection(.enabled).lineLimit(3)
            Spacer()
            Text("No AI service is connected.").font(.system(size: 11)).foregroundStyle(Palette.dim)
        }.padding(27).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(PaperBackground()).foregroundStyle(Palette.ink)
    }
}

struct PTDemoIntroduction: View {
    let start: () -> Void
    let cancel: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Demo").font(.system(size: 10, weight: .medium)).padding(.horizontal, 11).padding(.vertical, 5).foregroundStyle(Palette.accent).background(Palette.accent.opacity(0.14), in: Capsule())
                Text("Explore PT Launcher").font(.system(size: 23, weight: .semibold)).tracking(-0.6)
                Text("Try a few sample profiles. No accounts required.").font(.system(size: 11)).foregroundStyle(Palette.dim)
                VStack(alignment: .leading, spacing: 12) {
                    Label("Create and rename sample profiles", systemImage: "checkmark")
                    Label("Open and close sample workspaces", systemImage: "checkmark")
                    Label("Copy and verify fictional saved data", systemImage: "checkmark")
                    Label("Keep your real accounts untouched", systemImage: "checkmark")
                }.font(.system(size: 11)).padding(.vertical, 14)
                HStack(spacing: 10) {
                    Button("Start demo", action: start).buttonStyle(LauncherButton(.primary)).keyboardShortcut(.defaultAction)
                    Button("Maybe later", action: cancel).buttonStyle(LauncherButton()).keyboardShortcut(.cancelAction)
                }
            }.frame(width: 325, alignment: .leading)
            AccountArtwork(active: true).frame(width: 225)
        }.padding(28).frame(height: 365).background(PaperBackground()).foregroundStyle(Palette.ink)
    }
}
