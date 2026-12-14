import AppKit
import SwiftUI

@main struct PTRenderer {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let previewDefaults = UserDefaults(suiteName: "PTLauncherDesignPreview")!
        previewDefaults.removePersistentDomain(forName: "PTLauncherDesignPreview")
        // Fictional accounts on reserved example domains.
        var research = Profile(name: "Research", desktopPath: "/preview/research/desktop", codePath: "/preview/research/code")
        research.accountEmail = "research@example.com"; research.launchedAppVersion = "2.9939.4"
        var writing = Profile(name: "Writing", desktopPath: "/preview/writing/desktop", codePath: "/preview/writing/code")
        writing.accountEmail = "writing@example.com"; writing.launchedAppVersion = "2.9939.4"
        var dev = CodexProfile(name: "Dev", folder: "dev")
        dev.email = "dev@example.com"
        let playground = CodexProfile(name: "Playground", folder: "playground")
        func session(empty: Bool = false) -> PTSession {
            let session = PTSession(claude: ProfileStore(previewProfiles: empty ? [] : [research, writing], runningIDs: [research.id, writing.id]), codex: CodexProfileStore(previewProfiles: empty ? [] : [dev, playground]), isPreview: true)
            session.claude.usage[research.id] = .available(.init(source: .claude, capturedAt: .now.addingTimeInterval(-60), windows: [.init(id: "fh", title: "5 hours", usedPercent: 28, resetsAt: .now.addingTimeInterval(7200)), .init(id: "sd", title: "Weekly", usedPercent: 64, resetsAt: .now.addingTimeInterval(259200))]))
            session.claude.usage[writing.id] = .requiresSignIn
            for profile in [research, writing] { session.claude.accountStates[profile.id] = profile.accountEmail }
            session.codex.usage[dev.id] = .available(.init(source: .codex, capturedAt: .now, windows: [.init(id: "primary", title: "5 hours", usedPercent: 16, resetsAt: .now.addingTimeInterval(7200)), .init(id: "secondary", title: "Weekly", usedPercent: 83, resetsAt: .now.addingTimeInterval(172800))]))
            session.codex.usage[playground.id] = .unavailable("Sign in inside Codex to see usage")
            return session
        }
        func render<V: View>(_ name: String, _ view: V, _ scheme: ColorScheme) throws {
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!
            app.appearance = appearance
            var data: Data?
            appearance.performAsCurrentDrawingAppearance {
                let hosting = NSHostingView(rootView: view.environment(\.colorScheme, scheme).defaultAppStorage(previewDefaults))
                let size = hosting.fittingSize
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.appearance = appearance; window.contentView = hosting
                hosting.frame = NSRect(origin: .zero, size: size)
                hosting.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
                hosting.layoutSubtreeIfNeeded()
                if let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                    data = bitmap.representation(using: .png, properties: [:])
                    print("\(name): \(bitmap.pixelsWide)×\(bitmap.pixelsHigh)")
                }
                window.close()
            }
            guard let data else { fatalError("Could not render \(name)") }
            try data.write(to: output.appendingPathComponent(name + ".png"))
        }
        for scheme: ColorScheme in [.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            let data = session()
            try render("home-" + suffix, PTLauncherView(session: data, demo: .constant(false)).frame(width: 760, height: 540), scheme)
            try render("home-wide-" + suffix, PTLauncherView(session: data, demo: .constant(false)).frame(width: 1040, height: 740), scheme)
            try render("home-compact-" + suffix, PTLauncherView(session: data, demo: .constant(false)).frame(width: 660, height: 410), scheme)
            let pending = session()
            pending.claude.actions.enqueue(research.id, message: "Opening…") { try await Task.sleep(for: .seconds(60)) }
            try render("home-opening-" + suffix, PTLauncherView(session: pending, demo: .constant(false)).frame(width: 760, height: 540), scheme)
            data.codex.desktop.configurePreview(downloading: true)
            try render("codex-downloading-" + suffix, CodexSheetContent(store: data.codex, sheet: .updates), scheme)
            data.codex.desktop.configurePreview(ready: true)
            try render("codex-ready-" + suffix, CodexSheetContent(store: data.codex, sheet: .updates), scheme)
            data.codex.desktop.configurePreview()
            data.claude.desktop.configurePreview(installed: true, phase: .ready, update: true)
            try render("claude-ready-" + suffix, ClaudeDesktopView(desktop: data.claude.desktop).environmentObject(data.claude), scheme)
            data.claude.desktop.configurePreview(installed: true, checked: true)
            try render("welcome-" + suffix, PTLauncherView(session: session(empty: true), demo: .constant(false)).frame(width: 760, height: 540), scheme)
            try render("choose-" + suffix, PTProviderChooser(importing: false, choose: { _ in }), scheme)
            try render("copy-claude-" + suffix, MigrationView().environmentObject(data.claude), scheme)
            try render("copy-codex-" + suffix, CodexSheetContent(store: data.codex, sheet: .migrate), scheme)
            try render("create-claude-" + suffix, AddProfileView().environmentObject(data.claude), scheme)
            try render("create-codex-" + suffix, CodexSheetContent(store: data.codex, sheet: .add), scheme)
            try render("settings-" + suffix, PTSettingsView(session: data), scheme)
            data.claude.previewLibraryApps = true
            data.codex.previewLibraryApps = true
            try render("settings-applications-" + suffix, PTSettingsView(session: data), scheme)
            data.claude.previewLibraryApps = false
            data.codex.previewLibraryApps = false
            try render("settings-advanced-" + suffix, PTSettingsView(session: data, tab: "Advanced"), scheme)
            try render("demo-" + suffix, PTDemoIntroduction(start: {}, cancel: {}), scheme)
            try render("demo-workspace-" + suffix, PTDemoView(started: true), scheme)
            try render("update-claude-" + suffix, ClaudeDesktopView(desktop: data.claude.desktop).environmentObject(data.claude), scheme)
            try render("update-codex-" + suffix, CodexSheetContent(store: data.codex, sheet: .updates), scheme)
            if scheme == .dark {
                try render("store-01-profiles-dark", StoreCanvas(title: "Every profile, in one place.", subtitle: "Keep Claude and Codex accounts organized.", scheme: scheme, scale: 1.28) { PTLauncherView(session: data, demo: .constant(false)).frame(width: 660, height: 410) }, scheme)
                try render("store-04-copy-codex", StoreCanvas(title: "Keep your saved work close.", subtitle: "Copy your Codex setup into its own profile.", scheme: scheme, scale: 1.05) { CodexSheetContent(store: data.codex, sheet: .migrate) }, scheme)
            } else {
                try render("store-02-profiles-light", StoreCanvas(title: "A workspace for every account.", subtitle: "Open, focus, and close the profile you choose.", scheme: scheme, scale: 1.28) { PTLauncherView(session: data, demo: .constant(false)).frame(width: 660, height: 410) }, scheme)
                try render("store-03-copy-claude", StoreCanvas(title: "Bring your existing setup.", subtitle: "Verified copies. Your original files stay in place.", scheme: scheme, scale: 1.05) { MigrationView().environmentObject(data.claude) }, scheme)
            }
            let long = PTProfile(profileID: UUID(), provider: .codex, name: "A very long profile name used to check truncation and controls", email: "very.long.email.address@example.test", running: false)
            try render("long-name-" + suffix, PTProfileRow(profile: long, open: {}, close: {}, reveal: {}, rename: {}, remove: {}).padding(20).frame(width: 660).background(PaperBackground()), scheme)
        }
    }
}

/// Store artwork renders the production SwiftUI views with fictional data.
private struct StoreCanvas<Content: View>: View {
    let title: String
    let subtitle: String
    let scheme: ColorScheme
    let scale: CGFloat
    @ViewBuilder let content: () -> Content
    var body: some View {
        ZStack {
            (scheme == .dark ? Color(red: 0.065, green: 0.075, blue: 0.10) : Color(red: 0.94, green: 0.96, blue: 0.99))
            RadialGradient(colors: [Color.blue.opacity(scheme == .dark ? 0.14 : 0.09), .clear], center: .top, startRadius: 50, endRadius: 1050)
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    BrandMark()
                    Text("PT Launcher").font(.system(size: 17, weight: .semibold))
                }.padding(.top, 36)
                Text(title).font(.system(size: 40, weight: .semibold)).tracking(-1).padding(.top, 10)
                Text(subtitle).font(.system(size: 18)).foregroundStyle(.secondary)
                content().fixedSize()
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.14), radius: 28, y: 18)
                    .scaleEffect(scale).frame(height: 650)
                Spacer(minLength: 0)
            }
        }.frame(width: 1440, height: 900)
    }
}
