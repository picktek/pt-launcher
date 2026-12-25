import AppKit
import Combine
import SwiftUI

enum PTProvider: String, CaseIterable, Identifiable, Codable {
    case claude, codex
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String { self == .claude ? "bubble.left.and.text.bubble.right" : "chevron.left.forwardslash.chevron.right" }
    var detail: String { self == .claude ? "Conversations, projects & Claude Code" : "Coding sessions, worktrees & settings" }
}

struct PTProfile: Identifiable {
    let profileID: UUID
    let provider: PTProvider
    let name: String
    let email: String?
    let running: Bool
    var needsReopen = false
    var runtimeDetail: String?
    var runningVersionUnknown = false
    var accountDetail: String?
    var accountUnverified = false
    var usage: ProfileUsageState?
    var usageRefreshing = false
    var activity: String?
    var actionError: String?
    var actionsBlocked = false
    var id: String { provider.rawValue + ":" + profileID.uuidString }
}

enum PTSheet: Identifiable {
    case choose(importing: Bool), settings, claude(ProfileSheet), codex(CodexProfileSheet)
    case rename(PTProfile), remove(PTProfile)
    case updates(provider: PTProvider?, profileID: UUID?)
    var id: String {
        switch self {
        case .choose(let importing): "choose-\(importing)"
        case .settings: "settings"
        case .claude(let value): "claude-\(value.rawValue)"
        case .codex(let value): "codex-\(value.rawValue)"
        case .rename(let profile): "rename-\(profile.id)"
        case .remove(let profile): "remove-\(profile.id)"
        case .updates(let provider, let id): "updates-\(provider?.rawValue ?? "all")-\(id?.uuidString ?? "all")"
        }
    }
}

/// Provider stores retain their own formats and process identity checks.
/// The combined shell never translates credentials or adopts an unrelated process.
@MainActor final class PTSession: ObservableObject {
    let claude: ProfileStore
    let codex: CodexProfileStore
    let isPreview: Bool
    @Published var sheet: PTSheet?
    @Published var filter: PTProvider?
    @Published var search = ""
    @Published var error: String?
    @Published private(set) var updatingProfiles = false
    @Published private(set) var updateResults: [String: String] = [:]
    private var subscriptions = Set<AnyCancellable>()
    private var checkingUpdates = false
    var automaticallyDownloadUpdates: Bool { UserDefaults.standard.object(forKey: "automaticallyDownloadUpdates") as? Bool ?? true }

    convenience init() { self.init(claude: ProfileStore(), codex: CodexProfileStore()) }
    init(claude: ProfileStore, codex: CodexProfileStore, isPreview: Bool = false) {
        self.claude = claude; self.codex = codex; self.isPreview = isPreview
        claude.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        codex.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        claude.$sheet.dropFirst().sink { [weak self] value in
            guard let self else { return }
            if let value { self.sheet = .claude(value) }
            else if case .claude = self.sheet { self.sheet = nil }
        }.store(in: &subscriptions)
        codex.$sheet.dropFirst().sink { [weak self] value in
            guard let self else { return }
            if let value { self.sheet = .codex(value) }
            else if case .codex = self.sheet { self.sheet = nil }
        }.store(in: &subscriptions)
    }

    var profiles: [PTProfile] {
        claude.profiles.map { PTProfile(profileID: $0.id, provider: .claude, name: $0.name, email: $0.accountEmail, running: claude.running.contains($0.id), needsReopen: claude.needsReopen($0), runtimeDetail: claude.runtimeDetail($0), runningVersionUnknown: claude.running.contains($0.id) && claude.runningVersion($0) == nil, accountDetail: claude.accountStates[$0.id], accountUnverified: claude.accountStates[$0.id] == nil || claude.accountStates[$0.id] == "Account check unavailable", usage: claude.usage[$0.id] ?? .pending, usageRefreshing: claude.usageRefreshing.contains($0.id), activity: claude.actions.progress[$0.id], actionError: claude.actions.errors[$0.id], actionsBlocked: claude.busy || claude.desktop.phase == .installing) }
        + codex.profiles.map { PTProfile(profileID: $0.id, provider: .codex, name: $0.name, email: $0.email, running: codex.running.contains($0.id), needsReopen: codex.needsReopen($0), runtimeDetail: codex.runtimeDetail($0), runningVersionUnknown: codex.running.contains($0.id) && codex.runningBuild($0) == nil, accountDetail: codex.accountStates[$0.id], accountUnverified: codex.accountStates[$0.id] == nil || codex.accountStates[$0.id] == "Account check unavailable", usage: codex.usage[$0.id] ?? .pending, usageRefreshing: codex.usageRefreshing.contains($0.id), activity: codex.actions.progress[$0.id], actionError: codex.actions.errors[$0.id], actionsBlocked: codex.busy || codex.desktop.installing) }
    }
    var visibleProfiles: [PTProfile] {
        profiles.filter {
            (filter == nil || filter == $0.provider) && (search.isEmpty || ($0.name + " " + ($0.email ?? "")).localizedCaseInsensitiveContains(search))
        }
    }
    var changingProfiles: Bool { busy || claude.actions.busy || codex.actions.busy }
    var busy: Bool { updatingProfiles || claude.busy || codex.busy }
    var progress: String { claude.busy ? claude.progress : codex.progress }
    var problem: String? { error ?? claude.error ?? codex.error }
    var notice: String? { claude.notice ?? codex.notice }
    func clearMessages() { error = nil; claude.error = nil; codex.error = nil; claude.notice = nil; codex.notice = nil }
    func dismissedSheet() { claude.sheet = nil; codex.sheet = nil }

    func choose(_ provider: PTProvider, importing: Bool) {
        if provider == .claude { claude.sheet = importing ? .migrate : .add }
        else { codex.sheet = importing ? .migrate : .add }
    }
    func open(_ profile: PTProfile) {
        if profile.provider == .claude, let p = claude.profiles.first(where: { $0.id == profile.profileID }) {
            Task { await claude.launch(p) }
        } else if profile.provider == .codex {
            if profile.running { codex.focus(profile.profileID) } else { codex.open(profile.profileID) }
        }
    }
    func close(_ profile: PTProfile) {
        if profile.provider == .claude, let p = claude.profiles.first(where: { $0.id == profile.profileID }) {
            Task { await claude.close(p) }
        } else if profile.provider == .codex { codex.close(profile.profileID) }
    }
    func refreshUsage(_ profile: PTProfile) {
        guard !isPreview else { return }
        if profile.provider == .claude { Task { await claude.refreshUsage(profile.profileID) } }
        else { Task { await codex.refreshUsage(profile.profileID) } }
    }
    func signInForUsage(_ profile: PTProfile) {
        guard !isPreview, profile.provider == .claude else { return }
        Task { await claude.refreshUsage(profile.profileID, allowDesktopPermission: true) }
    }
    func reveal(_ profile: PTProfile) {
        if profile.provider == .claude, let p = claude.profiles.first(where: { $0.id == profile.profileID }) { claude.reveal(p) }
        else if profile.provider == .codex, let p = codex.profiles.first(where: { $0.id == profile.profileID }) { codex.reveal(p) }
    }
    func rename(_ profile: PTProfile, to name: String) {
        if profile.provider == .claude, let p = claude.profiles.first(where: { $0.id == profile.profileID }) { claude.rename(p, to: name) }
        else { codex.rename(profile.profileID, to: name) }
    }
    func remove(_ profile: PTProfile) {
        if profile.provider == .claude, let p = claude.profiles.first(where: { $0.id == profile.profileID }) { claude.remove(p) }
        else { codex.remove(profile.profileID) }
    }
    func updates(_ provider: PTProvider) async {
        if profiles.contains(where: { $0.provider == provider }) { sheet = .updates(provider: provider, profileID: nil); return }
        if provider == .claude { await claude.checkDesktopFromHome() }
        else {
            if codex.desktop.installed == nil || codex.desktop.updateAvailable || codex.desktop.hasPendingDownload || codex.desktop.failure != nil { codex.sheet = .updates; return }
            await codex.desktop.check(force: true)
            if codex.desktop.updateAvailable { codex.sheet = .updates }
            if automaticallyDownloadUpdates { codex.downloadCodexAutomatically() }
        }
    }
    func updateVersion(_ profile: PTProfile) -> String {
        if profile.provider == .claude, let p = claude.profiles.first(where: { $0.id == profile.profileID }) {
            return claude.installedApp(for: p)?.version ?? "Version unavailable"
        }
        if let p = codex.profiles.first(where: { $0.id == profile.profileID }), let app = codex.installedApp(for: p) { return "\(app.version) (\(app.build))" }
        return "Version unavailable"
    }
    func profileNeedsUpdate(_ profile: PTProfile) -> Bool {
        if profile.provider == .claude {
            guard let latest = claude.desktop.release.flatMap({ DesktopVersion($0.version) }), let p = claude.profiles.first(where: { $0.id == profile.profileID }) else { return false }
            return claude.installedApp(for: p).flatMap { DesktopVersion($0.version) }.map { $0 < latest } ?? true
        }
        guard let latest = codex.desktop.release, let p = codex.profiles.first(where: { $0.id == profile.profileID }) else { return false }
        return codex.installedApp(for: p).map { $0.build < latest.build } ?? true
    }
    func profileUpdateReady(_ profile: PTProfile) -> Bool { profile.provider == .claude ? claude.desktop.phase == .ready : codex.desktop.readyToInstall }
    func profileUpdateStatus(_ profile: PTProfile) -> String {
        if let result = updateResults[profile.id] { return result }
        let known = profile.provider == .claude ? claude.desktop.release != nil : codex.desktop.release != nil
        if !known { return "Check for updates" }
        if !profileNeedsUpdate(profile) { return "Up to date" }
        return profileUpdateReady(profile) ? "Ready to update" : "Update available"
    }
    func profileUpdatesStatus(_ provider: PTProvider) -> String {
        let items = profiles.filter { $0.provider == provider }
        guard !items.isEmpty else { return provider == .claude ? claude.desktop.homeStatus : codex.desktop.status }
        let working = provider == .claude ? claude.desktop.working || claude.desktop.phase == .installing : codex.desktop.checking || codex.desktop.downloading || codex.desktop.installing
        if working { return provider == .claude ? claude.desktop.homeStatus : codex.desktop.status }
        if items.contains(where: profileNeedsUpdate) {
            return items.contains(where: { profileNeedsUpdate($0) && profileUpdateReady($0) }) ? "Ready to update" : "Update available"
        }
        let lastChecked = provider == .claude ? claude.desktop.lastChecked : codex.desktop.checkedAt
        let failure = provider == .claude ? claude.desktop.failure : codex.desktop.failure
        guard failure == nil, let lastChecked, (0..<DesktopUpdatePolicy.checkInterval).contains(Date().timeIntervalSince(lastChecked)) else { return "Check updates" }
        if items.contains(where: \.needsReopen) { return "Reopen for update" }
        return "Profiles up to date"
    }
    func checkProfileUpdates() async {
        guard !isPreview, !updatingProfiles else { return }
        updateResults = [:]
        let claudeCheck = claude.desktop.check()
        await codex.desktop.check(force: true)
        await claudeCheck?.value
    }
    func downloadProfileUpdates(_ selection: [PTProfile]) {
        guard !isPreview, !busy else { return }
        if selection.contains(where: { $0.provider == .claude && profileNeedsUpdate($0) }) { claude.downloadClaude() }
        if selection.contains(where: { $0.provider == .codex && profileNeedsUpdate($0) }) { codex.downloadCodex() }
    }
    func installProfileUpdates(_ selection: [PTProfile]) async {
        guard !isPreview, !changingProfiles else { return }
        // Snapshot every selected process at the click, before any asynchronous
        // preparation. A process started later never inherits this approval.
        let approvals = Dictionary(selection.compactMap { profile -> (String, DesktopUpdateProcess)? in
            let approval = profile.provider == .claude ? claude.updateApproval(profile.profileID) : codex.updateApproval(profile.profileID)
            return approval.map { (profile.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        updatingProfiles = true
        defer { updatingProfiles = false }
        var ready: [PTProvider: [UUID]] = [:]
        for profile in selection where profileNeedsUpdate(profile) {
            guard profileUpdateReady(profile) else { updateResults[profile.id] = "Download the update first"; continue }
            ready[profile.provider, default: []].append(profile.profileID)
        }
        // Providers have separate stores and packages, so both batches run together.
        let claudeIDs = ready[.claude] ?? [], codexIDs = ready[.codex] ?? []
        async let claudeUpdates: Void = update(.claude, claudeIDs, approvals)
        async let codexUpdates: Void = update(.codex, codexIDs, approvals)
        _ = await (claudeUpdates, codexUpdates)
    }
    private func update(_ provider: PTProvider, _ ids: [UUID], _ approvals: [String: DesktopUpdateProcess]) async {
        guard !ids.isEmpty else { return }
        func key(_ id: UUID) -> String { provider.rawValue + ":" + id.uuidString }
        let closing = Dictionary(uniqueKeysWithValues: ids.compactMap { id in approvals[key(id)].map { (id, $0) } })
        let status: (UUID, String) -> Void = { [weak self] id, text in self?.updateResults[key(id)] = text }
        if provider == .claude { await claude.updateProfiles(ids, closing: closing, status: status) }
        else { await codex.updateProfiles(ids, closing: closing, status: status) }
    }
    func refresh() {
        guard !isPreview else { return }
        claude.refresh(); codex.refresh()
        Task { await checkUpdatesAutomatically() }
        Task { await codex.refreshAccountsIfNeeded() }
        Task { await claude.refreshUsageIfNeeded() }
    }
    func watchForUpdates() async {
        guard !isPreview else { return }
        while !Task.isCancelled {
            await claude.recoverRunningProfiles()
            await codex.recoverRunningProfiles()
            await checkUpdatesAutomatically()
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }
    /// Switches Claude's release channel and prepares the new channel's update.
    func claudeChannelChanged() async {
        guard !isPreview else { return }
        await claude.desktop.channelChanged()
        if automaticallyDownloadUpdates { claude.downloadClaudeAutomatically() }
    }
    func checkUpdatesAutomatically() async {
        guard !isPreview, !checkingUpdates, !changingProfiles else { return }
        checkingUpdates = true
        defer { checkingUpdates = false }
        await claude.desktop.refreshAccessibleInstallations()
        await codex.desktop.refreshAccessibleInstallations(in: codex.library)
        await claude.desktop.checkAutomatically()?.value
        if automaticallyDownloadUpdates { claude.downloadClaudeAutomatically() }
        codex.desktop.refresh(codex.library)
        await codex.desktop.check()
        if automaticallyDownloadUpdates { codex.downloadCodexAutomatically() }
    }
    var sharedLocation: String {
        URL(fileURLWithPath: claude.profilesLocation).resolvingSymlinksInPath().standardizedFileURL
            == codex.library.resolvingSymlinksInPath().standardizedFileURL
            ? claude.displayLocation : "Separate libraries · see Profiles"
    }
    func revealLibrary() {
        let url = URL(fileURLWithPath: claude.profilesLocation)
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path) }
        else { error = "Your library is created when you add your first profile." }
    }
    func chooseSharedLibrary() {
        guard !busy, !claude.actions.busy, !codex.actions.busy, claude.running.isEmpty, codex.running.isEmpty, !claude.desktop.installationInProgress, !codex.desktop.hasPendingDownload else {
            error = "Close managed profiles and finish downloads before switching libraries. All files stay in place."
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Choose PT Launcher Library"
        panel.message = "Choose a home for both apps. Existing libraries stay in place. Profiles and one _pt support folder live here."
        panel.prompt = "Use Library"
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.directoryURL = ProfileStore.suggestedRoot
        guard panel.runModal() == .OK, let url = panel.url else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        do {
            // Validate both registries before changing either active library.
            try ProfileStore.validateLibrary(url)
            _ = try CodexProfileStore.validateLibrary(url)
            try claude.connectLibrary(url)
            try codex.connectLibrary(url)
        }
        catch { self.error = error.localizedDescription }
    }
}
