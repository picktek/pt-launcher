import AppKit
import SwiftUI

#if !DESIGN_PREVIEW
@main struct PTLauncherApp: App {
    @StateObject private var session = PTSession()
    @AppStorage("appearance") private var appearance: LauncherAppearance = .system
    @State private var demo = false
    var body: some Scene {
        Window("PT Launcher", id: "main") {
            PTLauncherView(session: session, demo: $demo)
                .preferredColorScheme(appearance.colorScheme)
                .onChange(of: appearance, initial: true) { _, value in NSApp.appearance = value.native }
        }
        .windowStyle(.hiddenTitleBar).defaultSize(width: 760, height: 540).windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Profile…") { session.sheet = .choose(importing: false) }.keyboardShortcut("n").disabled(session.changingProfiles)
                Button("Copy Existing Profile…") { session.sheet = .choose(importing: true) }.disabled(session.changingProfiles)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { session.sheet = .settings }.keyboardShortcut(",")
            }
            CommandGroup(replacing: .help) {
                Button("Explore Demo…") { demo = true }
                Link("PT Launcher Support", destination: URL(string: "https://pt-launcher.ldev.cloud/support/")!)
            }
        }
    }
}

#endif

struct PTLauncherView: View {
    @ObservedObject var session: PTSession
    @Binding var demo: Bool
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Spacer().frame(width: 52)
                BrandMark()
                Text("PT Launcher").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { session.sheet = .settings } label: { Image(systemName: "gearshape") }.buttonStyle(IconButton()).accessibilityLabel("Settings")
            }.padding(.horizontal, 19).padding(.top, 5).padding(.bottom, 14)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    if !session.profiles.isEmpty {
                        filter("All", provider: nil)
                        ForEach(PTProvider.allCases) { provider in filter(provider.title, provider: provider) }
                    }
                    Spacer()
                    Button("New profile") { session.sheet = .choose(importing: false) }.buttonStyle(LauncherButton()).disabled(session.changingProfiles)
                    Button("Copy existing") { session.sheet = .choose(importing: true) }.buttonStyle(LauncherButton()).disabled(session.changingProfiles)
                }
                if session.profiles.count > 5 {
                    HStack(spacing: 6) { Image(systemName: "magnifyingglass"); TextField("Find profile", text: $session.search).textFieldStyle(.plain) }
                        .font(.system(size: 11)).foregroundStyle(Palette.dim).padding(9).background(Palette.inset, in: RoundedRectangle(cornerRadius: 8))
                }
                if session.profiles.isEmpty {
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Two workspaces.\nOne place.").font(.system(size: 25, weight: .semibold)).tracking(-0.7)
                            Text("Bring your accounts together.\nKeep each workspace your own.").font(.system(size: 12)).foregroundStyle(Palette.dim).lineSpacing(4)
                            Button("Bring my accounts") { session.sheet = .choose(importing: true) }.buttonStyle(LauncherButton(.primary)).padding(.top, 5)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        AccountArtwork(active: true)
                    }.padding(.vertical, 13).frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(session.visibleProfiles) { profile in
                                PTProfileRow(profile: profile, open: { session.open(profile) }, close: { session.close(profile) }, reveal: { session.reveal(profile) }, rename: { session.sheet = .rename(profile) }, remove: { session.sheet = .remove(profile) }, refreshUsage: { session.refreshUsage(profile) }, signInForUsage: { session.signInForUsage(profile) }, update: { session.sheet = .updates(provider: profile.provider, profileID: profile.profileID) })
                            }
                            if session.visibleProfiles.isEmpty { Text("No matching profiles.").font(.system(size: 12)).foregroundStyle(Palette.dim).padding(24) }
                        }.padding(1)
                    }.scrollIndicators(.hidden).frame(minHeight: 100, maxHeight: .infinity)
                }
                if !session.profiles.isEmpty {
                    HStack {
                        Text(session.profiles.count == 1 ? "1 profile" : "\(session.profiles.count) profiles")
                        Spacer()
                        let running = session.profiles.filter(\.running).count
                        if running > 0 { Text("\(running) running") }
                    }.font(.system(size: 10)).foregroundStyle(Palette.dim)
                }

                if session.busy {
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text(session.progress).font(.system(size: 12)) }
                }
                if let message = session.problem ?? session.notice {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: session.problem == nil ? "checkmark.circle" : "exclamationmark.circle")
                        Text(message).font(.system(size: 11)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button { session.clearMessages() } label: { Image(systemName: "xmark") }.buttonStyle(IconButton()).accessibilityLabel("Dismiss message")
                    }.foregroundStyle(Palette.dim).padding(12).background(Palette.inset, in: RoundedRectangle(cornerRadius: 10))
                }
                Rectangle().fill(Palette.line).frame(height: 0.7)
                HStack(spacing: 15) {
                    updateButton(.claude, status: session.profileUpdatesStatus(.claude))
                    updateButton(.codex, status: session.profileUpdatesStatus(.codex))
                    Spacer(minLength: 5)
                    if !session.profiles.isEmpty {
                        Button("Update all…") { session.sheet = .updates(provider: nil, profileID: nil) }.buttonStyle(.plain).font(.system(size: 10)).disabled(session.changingProfiles)
                    }
                    Button("Explore demo") { demo = true }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(Palette.dim)
                }
            }.padding(.horizontal, 28).padding(.top, 7).padding(.bottom, 23)
        }.frame(minWidth: 660, idealWidth: 760, maxWidth: .infinity, minHeight: 410, idealHeight: 540, maxHeight: .infinity).background(PaperBackground()).foregroundStyle(Palette.ink)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: session.filter)
            .sheet(item: $session.sheet, onDismiss: session.dismissedSheet) { sheet in sheetContent(sheet) }
            .sheet(isPresented: $demo) { PTDemoView() }
            .task { await session.watchForUpdates() }
            .task {
                guard !session.isPreview else { return }
                while !Task.isCancelled {
                    // Keep readings fresh while the user is working in a provider
                    // app. Neither provider's network requests should delay the other.
                    session.claude.refreshAccountEmails()
                    async let claude: Void = session.claude.refreshUsageIfNeeded()
                    async let codex: Void = session.codex.refreshAccountsIfNeeded()
                    _ = await (claude, codex)
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                }
            }
            .onChange(of: scenePhase) { _, phase in if phase == .active { session.refresh() } }
    }
    private func filter(_ title: String, provider: PTProvider?) -> some View {
        Button { session.filter = provider } label: {
            Text(title).font(.system(size: 11, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(session.filter == provider ? Palette.onInk : Palette.ink)
                .background(session.filter == provider ? Palette.ink : Palette.inset, in: Capsule())
                .overlay(Capsule().strokeBorder(session.filter == provider ? Palette.line : .clear, lineWidth: 0.7))
        }.buttonStyle(.plain).accessibilityAddTraits(session.filter == provider ? .isSelected : [])
    }
    private func updateButton(_ provider: PTProvider, status: String) -> some View {
        Button { Task { await session.updates(provider) } } label: {
            HStack(spacing: 5) {
                Image(systemName: provider.symbol)
                Text(provider.title + " · " + status).lineLimit(1)
            }.font(.system(size: 10)).foregroundStyle(Palette.dim)
        }.buttonStyle(.plain).help(provider == .claude ? session.claude.desktopHomeHelp : session.codex.desktop.homeHelp)
    }
    @ViewBuilder private func sheetContent(_ sheet: PTSheet) -> some View {
        switch sheet {
        case .choose(let importing): PTProviderChooser(importing: importing) { session.choose($0, importing: importing) }
        case .settings: PTSettingsView(session: session)
        case .claude(let route):
            switch route {
            case .add: AddProfileView().environmentObject(session.claude)
            case .migrate: MigrationView().environmentObject(session.claude)
            case .desktop: ClaudeDesktopView(desktop: session.claude.desktop).environmentObject(session.claude)
            case .settings: PTSettingsView(session: session)
            }
        case .codex(let route):
            if route == .settings { PTSettingsView(session: session) } else { CodexSheetContent(store: session.codex, sheet: route) }
        case .rename(let profile): PTRenameView(profile: profile) { session.rename(profile, to: $0) }
        case .remove(let profile): PTRemoveView(profile: profile) { session.remove(profile) }
        case .updates(let provider, let id): PTProfileUpdatesView(session: session, provider: provider, profileID: id)
        }
    }
}

struct PTProfileRow: View {
    let profile: PTProfile
    let open: () -> Void
    let close: () -> Void
    let reveal: () -> Void
    let rename: () -> Void
    let remove: () -> Void
    var refreshUsage: () -> Void = {}
    var signInForUsage: () -> Void = {}
    var update: () -> Void = {}
    @State private var showingActions = false
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
          HStack(spacing: 13) {
            PTProviderGlyph(provider: profile.provider).frame(width: 23, height: 30).padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 5) {
                Text(profile.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(profile.provider.title).fontWeight(.medium)
                    Text("·")
                    Text(profile.email ?? "Account not detected yet").lineLimit(1).textSelection(.enabled)
                    if profile.email != nil && profile.accountUnverified { Text("· last known") }
                }.font(.system(size: 10)).foregroundStyle(Palette.dim).help(profile.accountDetail ?? "Account email verified from this profile’s account metadata.")
                if let detail = profile.runtimeDetail { Text(detail).font(.system(size: 9)).foregroundStyle(Palette.dim).lineLimit(1).help(detail) }
            }
            Spacer(minLength: 4)
            HStack(spacing: 5) {
                if profile.activity != nil { ProgressView().controlSize(.mini) }
                else { Circle().fill(profile.needsReopen ? Palette.accent : profile.running ? Palette.sage : Palette.dim.opacity(0.7)).frame(width: 5, height: 5) }
                Text(profile.activity ?? (profile.needsReopen ? "Reopen" : profile.running ? "Running" : "Stopped")).font(.system(size: 10)).foregroundStyle(Palette.dim)
            }.frame(width: 80, alignment: .leading)
                .help(profile.needsReopen ? "An update is installed. Close and reopen this profile when you’re ready to use it." : profile.runtimeDetail ?? (profile.running ? "This profile is running." : "This profile is closed."))
            Button(profile.running ? "Focus" : "Open", action: open).buttonStyle(LauncherButton()).disabled(profile.activity != nil || profile.actionsBlocked)
            Button("Close", action: close).buttonStyle(LauncherButton()).disabled(!profile.running || profile.activity != nil || profile.actionsBlocked)
            Button { showingActions.toggle() } label: { Image(systemName: "ellipsis").frame(width: 17) }
                .buttonStyle(IconButton()).disabled(profile.activity != nil || profile.actionsBlocked).accessibilityLabel("Options for \(profile.name)")
                .popover(isPresented: $showingActions, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(profile.name).font(.system(size: 11, weight: .semibold)).lineLimit(2).padding(.horizontal, 10).padding(.vertical, 7)
                        PTActionChoice(title: "Rename profile", symbol: "pencil") { showingActions = false; rename() }
                        PTActionChoice(title: "Show folder", symbol: "folder") { showingActions = false; reveal() }
                        PTActionChoice(title: "Update this profile…", symbol: "arrow.down.circle") { showingActions = false; update() }
                        Rectangle().fill(Palette.line).frame(height: 0.5).padding(.vertical, 3)
                        PTActionChoice(title: "Remove from list", symbol: "minus.circle") { showingActions = false; remove() }
                    }.padding(8).frame(width: 220).foregroundStyle(Palette.ink).background(PaperBackground())
                }

          }
          if let message = profile.actionError {
              Label(message, systemImage: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(Palette.accent).fixedSize(horizontal: false, vertical: true)
          }
          if let usage = profile.usage {
              Rectangle().fill(Palette.line.opacity(0.65)).frame(height: 0.5)
              ProfileUsageView(state: usage, provider: profile.provider, refreshing: profile.usageRefreshing, refresh: refreshUsage, signIn: signInForUsage)
          }
        }.padding(.horizontal, 14).padding(.vertical, 11).background(Palette.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.line, lineWidth: 0.7))
            .shadow(color: Palette.shadow.opacity(0.4), radius: 4, y: 2)
    }
}

struct PTProviderChooser: View {
    let importing: Bool
    let choose: (PTProvider) -> Void
    @State private var selected: PTProvider = .claude
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 0) {
            Text(importing ? "Copy existing profile" : "New profile").font(.system(size: 12, weight: .medium)).padding(16).frame(maxWidth: .infinity)
            Rectangle().fill(Palette.line).frame(height: 0.5)
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 19) {
                    Label(importing ? "Copy existing" : "New profile", systemImage: importing ? "square.on.square" : "person.crop.rectangle.badge.plus")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink).frame(maxWidth: .infinity, alignment: .leading)
                    Text(importing ? "Bring saved work from this Mac." : "Start fresh with Claude or Codex.").font(.system(size: 10)).foregroundStyle(Palette.dim).lineSpacing(3)
                    Spacer()
                }.padding(17).frame(width: 180).frame(maxHeight: .infinity).background(Palette.inset.opacity(0.5))
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 5) { Text("Choose an app").font(.system(size: 16, weight: .medium)); Text("Select which app this profile will use.").font(.system(size: 11)).foregroundStyle(Palette.dim) }
                    HStack(spacing: 14) {
                        ForEach(PTProvider.allCases) { provider in
                            Button { selected = provider } label: {
                                VStack(spacing: 13) {
                                    PTProviderGlyph(provider: provider).frame(width: 38, height: 47)
                                    Text(provider.title).font(.system(size: 12, weight: .medium))
                                    Image(systemName: selected == provider ? "checkmark.circle.fill" : "circle").font(.system(size: 19)).foregroundStyle(selected == provider ? Palette.accent : Palette.dim)
                                }.frame(maxWidth: .infinity).padding(.vertical, 23)
                                    .background((provider == .claude ? Palette.peach : Palette.softSage).opacity(selected == provider ? 0.5 : 0.16), in: RoundedRectangle(cornerRadius: 9))
                                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected == provider ? Palette.accent.opacity(0.55) : Palette.line, lineWidth: 0.8))
                            }.buttonStyle(.plain).accessibilityAddTraits(selected == provider ? .isSelected : [])
                        }
                    }
                    Text(importing ? "Your original profile stays in place. Only its saved data is copied." : "Each profile keeps its own sign-in, settings and saved work.").font(.system(size: 10)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    HStack { Spacer(); Button("Cancel") { dismiss() }.buttonStyle(LauncherButton()); Button("Continue") { choose(selected) }.buttonStyle(LauncherButton(.primary)).keyboardShortcut(.defaultAction) }
                }.padding(23).frame(width: 345)
            }.frame(height: 330)
        }.background(PaperBackground()).foregroundStyle(Palette.ink)
    }
}

struct PTProviderGlyph: View {
    let provider: PTProvider
    var body: some View {
        GeometryReader { bounds in
            let w = bounds.size.width, h = bounds.size.height
            let colors: [Color] = provider == .claude ? [Color(red: 0.99, green: 0.81, blue: 0.72), Color(red: 0.78, green: 0.49, blue: 0.4)] : [Color(red: 0.66, green: 0.85, blue: 1), Color(red: 0.27, green: 0.55, blue: 0.86)]
            ZStack {
                Path { p in p.move(to: CGPoint(x: w * 0.13, y: h * 0.07)); p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.24)); p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.95)); p.addLine(to: CGPoint(x: w * 0.13, y: h * 0.79)); p.closeSubpath() }
                    .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                Path { p in p.move(to: CGPoint(x: w * 0.78, y: h * 0.24)); p.addLine(to: CGPoint(x: w * 0.96, y: h * 0.15)); p.addLine(to: CGPoint(x: w * 0.96, y: h * 0.86)); p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.95)); p.closeSubpath() }
                    .fill(colors[1].opacity(0.8))
            }.shadow(color: colors[1].opacity(0.18), radius: 3, y: 2)
        }.accessibilityHidden(true)
    }
}

struct PTFlowLayout<Content: View>: View {
    let title: String
    let provider: PTProvider
    var copying = false
    var stage = 0
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 12, weight: .medium)).padding(15).frame(maxWidth: .infinity)
            Rectangle().fill(Palette.line).frame(height: 0.5)
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 10) { PTProviderGlyph(provider: provider).frame(width: 20, height: 28); Text(provider.title).font(.system(size: 13, weight: .medium)) }.padding(.bottom, 10)
                    ForEach(0..<3) { index in
                        HStack(alignment: .top, spacing: 9) {
                            ZStack {
                                Circle().fill(index == stage ? Palette.accent : Palette.line).frame(width: 25, height: 25)
                                Text("\(index + 1)").font(.system(size: 10, weight: .medium)).foregroundStyle(index == stage ? .white : Palette.dim)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text((copying ? ["Select profile", "Copy", "Verify"] : ["Choose app", "Configure", "Open"])[index]).font(.system(size: 11, weight: .medium))
                                Text((copying ? ["Choose saved data.", "Keep the original.", "Check every file."] : ["Your workspace app.", "A name and a home.", "Sign in when ready."])[index]).font(.system(size: 9)).foregroundStyle(Palette.dim)
                            }
                        }.padding(9).frame(maxWidth: .infinity, alignment: .leading).background(index == stage ? Palette.accent.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 8))
                    }
                    Spacer(minLength: 20)
                }.padding(15).frame(width: 162).frame(maxHeight: .infinity).background(Palette.inset.opacity(0.5))
                VStack(alignment: .leading, spacing: 18) { content() }.padding(24).frame(width: 410)
            }.fixedSize(horizontal: false, vertical: true)
        }.background(PaperBackground()).foregroundStyle(Palette.ink).tint(Palette.accent)
    }
}

struct PTSettingsView: View {
    @AppStorage("automaticallyDownloadUpdates") private var automaticallyDownloadUpdates = true
    @AppStorage(ClaudeUpdateChannel.defaultsKey) private var claudeChannel: ClaudeUpdateChannel = .stable
    @ObservedObject var session: PTSession
    @AppStorage("appearance") private var appearance: LauncherAppearance = .system
    @Environment(\.dismiss) private var dismiss
    @State private var tab = "General"
    private let tabs = [("General", "gearshape"), ("Profiles", "folder"), ("Appearance", "circle.lefthalf.filled"), ("Advanced", "slider.horizontal.3"), ("About", "info.circle")]
    #if DESIGN_PREVIEW
    init(session: PTSession, tab: String = "General") {
        self.session = session
        _tab = State(initialValue: tab)
    }
    #endif
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                BrandMark().padding(.vertical, 12).padding(.leading, 8)
                ForEach(tabs, id: \.0) { name, icon in
                    Button { tab = name } label: {
                        Label(name, systemImage: icon).font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 9).padding(.vertical, 10)
                            .foregroundStyle(tab == name ? .white : Palette.ink)
                            .background(tab == name ? Palette.accent : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }.buttonStyle(.plain).accessibilityAddTraits(tab == name ? .isSelected : [])
                }
                Spacer()
            }.padding(10).frame(width: 135).background(Palette.inset.opacity(0.7))
            Rectangle().fill(Palette.line).frame(width: 0.5)
            VStack(alignment: .leading, spacing: 0) {
                HStack { Text("Settings").font(.system(size: 13, weight: .medium)); Spacer(); Button { dismiss() } label: { Image(systemName: "xmark") }.buttonStyle(IconButton()).accessibilityLabel("Close Settings") }.padding(.horizontal, 22).padding(.vertical, 10)
                Rectangle().fill(Palette.line).frame(height: 0.5)
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        switch tab {
                        case "General": general
                        case "Profiles": profiles
                        case "Appearance": appearancePanel
                        case "Advanced": advanced
                        default: about
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(23)
                }.scrollIndicators(.hidden)
                if let problem = session.problem { Text(problem).font(.system(size: 10)).foregroundStyle(Palette.dim).padding(16).fixedSize(horizontal: false, vertical: true) }
            }.frame(width: 405)
        }.frame(height: 405).background(PaperBackground()).foregroundStyle(Palette.ink)
    }
    private func caption(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) { Text(title).font(.system(size: 12, weight: .medium)); Text(detail).font(.system(size: 10)).foregroundStyle(Palette.dim).lineSpacing(2).fixedSize(horizontal: false, vertical: true) }
    }
    private var general: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                caption("Default profile folder", "Keep profiles together in a folder you choose.")
                HStack(spacing: 8) {
                    Text(session.sharedLocation).font(.system(size: 10)).lineLimit(1).truncationMode(.middle).padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Palette.inset, in: RoundedRectangle(cornerRadius: 6))
                    Button("Change…") { session.chooseSharedLibrary() }.buttonStyle(LauncherButton())
                }
            }
            Divider().overlay(Palette.line)
            HStack {
                caption("App updates", "Downloads prepare in the background. Install only when you choose Update.")
                Spacer()
            }
            Toggle("Download updates automatically", isOn: $automaticallyDownloadUpdates).font(.system(size: 11)).toggleStyle(.switch)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Claude channel").font(.system(size: 11))
                    Spacer()
                    Picker("Claude channel", selection: $claudeChannel) {
                        ForEach(ClaudeUpdateChannel.allCases) { Text($0.title).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    .disabled(session.claude.desktop.phase == .installing)
                }
                Text("\(claudeChannel.detail) Switching back to Stable keeps newer copies until Stable catches up. Codex has one public channel.")
                    .font(.system(size: 10)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            }
            .onChange(of: claudeChannel) { Task { await session.claudeChannelChanged() } }
            VStack(alignment: .leading, spacing: 10) {
                HStack { Button("Claude updates") { session.claude.sheet = .desktop }.buttonStyle(LauncherButton()); Button("Codex updates") { session.codex.sheet = .updates }.buttonStyle(LauncherButton()) }
                if session.claude.hasLibraryApps || session.codex.hasLibraryApps {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Move existing app copies to Applications. Close their windows first; profile data stays in your library.").font(.system(size: 11)).foregroundStyle(Palette.dim)
                        HStack {
                            if session.claude.hasLibraryApps { Button("Move Claude apps") { Task { await session.claude.moveAppsToApplications() } }.buttonStyle(LauncherButton()) }
                            if session.codex.hasLibraryApps { Button("Move Codex apps") { session.codex.moveAppsToApplications() }.buttonStyle(LauncherButton()) }
                        }.disabled(session.changingProfiles || session.claude.desktop.working || session.codex.desktop.downloading)
                        if session.claude.busy || session.codex.busy {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(session.claude.busy ? session.claude.progress : session.codex.progress).font(.system(size: 10)).foregroundStyle(Palette.dim)
                            }
                        }
                    }
                }
            }
            Divider().overlay(Palette.line)
            HStack { caption("Data", "Profiles stay visible. Supporting files live in _pt."); Spacer(); Button("Open in Finder") { session.revealLibrary() }.buttonStyle(LauncherButton()) }
        }
    }
    private var profiles: some View {
        VStack(alignment: .leading, spacing: 19) {
            caption("Your profile libraries", "Connect an existing launcher folder to keep using its profiles. Original libraries stay in place.")
            libraryRow(.claude, location: session.claude.displayLocation) { session.claude.chooseLocation() }
            libraryRow(.codex, location: session.codex.displayLocation) { session.codex.chooseLibrary() }
            Divider().overlay(Palette.line)
            caption("Bring your saved work", "Copy an existing account, verify the saved data, and keep the original.")
            Button("Copy existing profile…") { session.sheet = .choose(importing: true) }.buttonStyle(LauncherButton())
        }
    }
    private var appearancePanel: some View {
        VStack(alignment: .leading, spacing: 20) {
            caption("Appearance", "Choose a look, or follow your Mac.")
            HStack(spacing: 11) {
                ForEach(LauncherAppearance.allCases, id: \.self) { choice in
                    Button { appearance = choice } label: {
                        VStack(spacing: 12) {
                            ZStack(alignment: .topLeading) {
                                RoundedRectangle(cornerRadius: 5).fill(choice == .dark ? Color(white: 0.16) : choice == .light ? Color(white: 0.97) : Palette.paper)
                                VStack(spacing: 4) { ForEach(0..<3) { _ in RoundedRectangle(cornerRadius: 3).fill(choice == .dark ? Color(white: 0.25) : Color(white: 0.86)).frame(height: 7) } }.padding(9)
                            }.frame(width: 74, height: 47)
                            Text(choice.title).font(.system(size: 10))
                        }.padding(10).background(Palette.surface, in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(appearance == choice ? Palette.accent : Palette.line, lineWidth: appearance == choice ? 1.5 : 0.7))
                    }.buttonStyle(.plain).accessibilityAddTraits(appearance == choice ? .isSelected : [])
                }
            }
            caption("Easy on the eyes", "Motion follows the Reduce Motion setting on your Mac.")
        }
    }
    private var advanced: some View {
        VStack(alignment: .leading, spacing: 17) {
            caption("Profile launching", "macOS asks for access once. PT Launcher handles the setup.")
            HStack { Text("Claude").font(.system(size: 12)); Spacer(); StatusPill(text: session.claude.helperReady ? "Ready" : "Needs setup", active: session.claude.helperReady); Button(session.claude.helperReady ? "Turn off" : "Set up") { if session.claude.helperReady { session.claude.disableHelper() } else { Task { await session.claude.setup() } } }.buttonStyle(LauncherButton()) }
            caption("Codex", "Profile access is set up when you first open an account.")
        }
    }
    private var about: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) { Image("PTBrand").resizable().frame(width: 55, height: 55); VStack(alignment: .leading, spacing: 5) { Text("PT Launcher").font(.system(size: 19, weight: .semibold)); Text("1.0 (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "6")) · by Picktek").font(.system(size: 11)).foregroundStyle(Palette.dim) } }
            caption("Two workspaces. One place.", "An independent utility for separate accounts and familiar workspaces.")
            Text("PT Launcher is not affiliated with Anthropic or OpenAI. Claude and Codex are provided by their respective developers.").font(.system(size: 10)).foregroundStyle(Palette.dim).lineSpacing(3)
            HStack { Link("Support", destination: URL(string: "https://pt-launcher.ldev.cloud/support/")!); Link("Privacy", destination: URL(string: "https://pt-launcher.ldev.cloud/privacy/")!) }.font(.system(size: 11)).foregroundStyle(Palette.accent)
        }
    }
    private func libraryRow(_ provider: PTProvider, location: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            PTProviderGlyph(provider: provider).frame(width: 20, height: 28)
            VStack(alignment: .leading, spacing: 4) { Text(provider.title).font(.system(size: 12, weight: .medium)); Text(location).font(.system(size: 10)).foregroundStyle(Palette.dim).lineLimit(1).truncationMode(.middle) }
            Spacer(); Button("Connect…", action: action).buttonStyle(LauncherButton())
        }
    }
}

struct PTRenameView: View {
    let profile: PTProfile
    let save: (String) -> Void
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SheetLayout(eyebrow: "Profile name", title: "Make it easy to recognize.", subtitle: "The profile’s files stay in their current folder.") {
            TextField("Profile name", text: $name).textFieldStyle(.roundedBorder)
            HStack { Button("Cancel") { dismiss() }.buttonStyle(LauncherButton()); Spacer(); Button("Save name") { save(name); dismiss() }.buttonStyle(LauncherButton(.primary)).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).keyboardShortcut(.defaultAction) }
        }.onAppear { name = profile.name }
    }
}

struct PTRemoveView: View {
    let profile: PTProfile
    let remove: () -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SheetLayout(eyebrow: "Profile list", title: "Remove \(profile.name)?", subtitle: "Its files stay in your library. Any running window stays open.") {
            HStack { Button("Keep profile") { dismiss() }.buttonStyle(LauncherButton()); Spacer(); Button("Remove from list") { remove(); dismiss() }.buttonStyle(LauncherButton(.primary)) }
        }
    }
}

struct PTActionChoice: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 11)).frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(hovered ? Palette.accent.opacity(0.12) : Palette.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).onHover { hovered = $0 }
    }
}

struct PTDisclosure<Content: View>: View {
    let title: String
    @Binding var expanded: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduced
    init(_ title: String, isExpanded: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title; _expanded = isExpanded; self.content = content
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button { withAnimation(reduced ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() } } label: {
                HStack { Text(title); Spacer(); Image(systemName: expanded ? "minus.circle" : "plus.circle") }.font(.system(size: 11)).padding(10).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel((expanded ? "Hide " : "Show ") + title)
            if expanded { content().padding(.horizontal, 10).padding(.bottom, 10).transition(.opacity) }
        }.background(Palette.inset.opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct PTProfileUpdatesView: View {
    @ObservedObject var session: PTSession
    let provider: PTProvider?
    let profileID: UUID?
    @Environment(\.dismiss) private var dismiss
    private var selection: [PTProfile] {
        session.profiles.filter { (provider == nil || $0.provider == provider) && (profileID == nil || $0.profileID == profileID) }
    }
    private var pending: [PTProfile] { selection.filter(session.profileNeedsUpdate) }
    private var ready: [PTProfile] { pending.filter(session.profileUpdateReady) }
    private var downloading: Bool { session.claude.desktop.working || session.codex.desktop.downloading || session.codex.desktop.checking }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(profileID == nil ? "Profile updates" : "Update this profile").font(.system(size: 17, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(LauncherButton()).disabled(session.updatingProfiles)
            }
            Text("Each profile uses its own app copy. Updating a running profile closes it normally and reopens it. Stopped profiles stay stopped.")
                .font(.system(size: 12)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(selection) { profile in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(profile.name + " · " + profile.provider.title).font(.system(size: 13, weight: .medium))
                                Text(session.updateVersion(profile)).font(.system(size: 11)).foregroundStyle(Palette.dim)
                                Text(session.profileUpdateStatus(profile)).font(.system(size: 11)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Button("Update") { Task { await session.installProfileUpdates([profile]) } }
                                .buttonStyle(LauncherButton()).disabled(session.changingProfiles || !session.profileNeedsUpdate(profile) || !session.profileUpdateReady(profile))
                        }.padding(12).background(Palette.inset, in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }.frame(maxHeight: 300)
            if provider == nil || provider == .claude {
                Text("Claude · " + session.profileUpdatesStatus(.claude)).font(.system(size: 11)).foregroundStyle(Palette.dim)
                if let failure = session.claude.desktop.failure { Text(failure).font(.system(size: 11)).foregroundStyle(Palette.accent).textSelection(.enabled) }
            }
            if provider == nil || provider == .codex {
                Text("Codex · " + session.profileUpdatesStatus(.codex)).font(.system(size: 11)).foregroundStyle(Palette.dim)
                if let failure = session.codex.desktop.failure { Text(failure).font(.system(size: 11)).foregroundStyle(Palette.accent).textSelection(.enabled) }
            }
            Text("Checks every hour · Failed checks and downloads retry every 10 minutes while Launcher is running.")
                .font(.system(size: 10)).foregroundStyle(Palette.dim)
            HStack {
                Button("Check now") { Task { await session.checkProfileUpdates() } }.buttonStyle(LauncherButton()).disabled(downloading || session.changingProfiles)
                Button("Download updates") { session.downloadProfileUpdates(selection) }.buttonStyle(LauncherButton()).disabled(downloading || session.changingProfiles || pending.isEmpty || ready.count == pending.count)
                Spacer()
                if session.updatingProfiles || downloading { ProgressView().controlSize(.small) }
                Button(profileID == nil ? (ready.count == pending.count ? "Update all (\(ready.count))" : "Update ready (\(ready.count))") : "Update profile") {
                    Task { await session.installProfileUpdates(ready) }
                }.buttonStyle(LauncherButton(.primary)).disabled(session.changingProfiles || ready.isEmpty)
            }
        }.padding(24).frame(width: 620).background(PaperBackground()).foregroundStyle(Palette.ink)
            .interactiveDismissDisabled(session.updatingProfiles)
            .task { await session.checkProfileUpdates() }
    }
}
