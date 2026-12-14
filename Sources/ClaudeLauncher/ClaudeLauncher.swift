import AppKit
import SwiftUI

enum LauncherAppearance: String, CaseIterable {
    case system, light, dark
    var title: String { rawValue.capitalized }
    var symbol: String { switch self { case .system: "circle.lefthalf.filled"; case .light: "sun.max"; case .dark: "moon" } }
    var colorScheme: ColorScheme? { switch self { case .system: nil; case .light: .light; case .dark: .dark } }
    var native: NSAppearance? { switch self { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) } }
}

enum Palette {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        })
    }
    static let paper = adaptive(0xf4f5f8, 0x202329)
    static let surface = adaptive(0xffffff, 0x292d34)
    static let inset = adaptive(0xeceef3, 0x262a31)
    static let ink = adaptive(0x17202c, 0xf3f5f9)
    static let dim = adaptive(0x747c8a, 0xa4adbc)
    static let line = adaptive(0xdce0e8, 0x3b414d)
    static let accent = adaptive(0x1670ec, 0x1679ff)
    static let accentEnd = adaptive(0x1266df, 0x126ce8)
    static let onAccent = adaptive(0xffffff, 0xffffff)
    static let onInk = adaptive(0xffffff, 0x1c2533)
    static let sage = adaptive(0x499b6b, 0x83cda1)
    static let sageSurface = adaptive(0xe8f2ed, 0x273a32)
    static let peach = adaptive(0xf4dad3, 0x563e40)
    static let sand = adaptive(0xd6dfef, 0x38475e)
    static let softSage = adaptive(0xd6e7f6, 0x304860)
    static let shadow = Color.black.opacity(0.07)
    static let avatarColors = [adaptive(0xa45438, 0xd89d7b), adaptive(0x5e6c52, 0xa5b493), adaptive(0x846837, 0xccb284), adaptive(0x78645c, 0xbda298)]
}
struct PaperBackground: View {
    var body: some View {
        Palette.paper.overlay(alignment: .topTrailing) {
            RadialGradient(colors: [Palette.softSage.opacity(0.16), .clear], center: .topTrailing, startRadius: 0, endRadius: 420)
        }
    }
}
struct Eyebrow: View {
    let text: String
    var color: Color = Palette.dim
    var body: some View { Text(text.uppercased()).font(.system(size: 9, weight: .semibold)).tracking(1.8).foregroundStyle(color) }
}
struct BrandMark: View {
    var body: some View { Image("PTBrand").resizable().interpolation(.high).frame(width: 25, height: 25).accessibilityHidden(true) }
}
enum ButtonKind { case primary, secondary, quiet }
struct LauncherButton: ButtonStyle {
    var kind: ButtonKind = .quiet
    init(_ kind: ButtonKind = .quiet) { self.kind = kind }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    private var foreground: Color { kind == .primary ? Palette.onAccent : kind == .secondary ? Palette.onInk : Palette.ink }
    private var fill: Color { kind == .primary ? Palette.accent : kind == .secondary ? Palette.ink : Palette.surface }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 11, weight: .medium)).padding(.horizontal, 13).frame(minHeight: 31)
            .foregroundStyle(foreground)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [fill, kind == .primary ? Palette.accentEnd : fill], startPoint: .top, endPoint: .bottom))
            }
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(kind == .quiet ? Palette.line : Color.white.opacity(0.12), lineWidth: 1))
            .shadow(color: kind == .quiet ? .clear : Palette.shadow, radius: hovering ? 7 : 3, y: hovering ? 3 : 1)
            .opacity(enabled ? 1 : 0.4).brightness(hovering && enabled ? 0.025 : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .offset(y: hovering && enabled && !configuration.isPressed && !reduceMotion ? -1 : 0)
            .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovering).onHover { hovering = $0 }
    }
}
struct IconButton: ButtonStyle {
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13)).foregroundStyle(Palette.dim).frame(width: 28, height: 28)
            .background(hovering ? Palette.inset : .clear, in: RoundedRectangle(cornerRadius: 8))
            .opacity(enabled ? (configuration.isPressed ? 0.55 : 1) : 0.4).onHover { hovering = $0 }
    }
}
struct ActionLabel: View {
    let text: String
    var symbol = "arrow.up.right"
    var body: some View { HStack(spacing: 9) { Text(text); Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) } }
}
struct Monogram: View {
    let name: String
    var size: CGFloat = 43
    var color: Color? = nil
    private var tint: Color { color ?? Palette.avatarColors[name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % Palette.avatarColors.count] }
    var body: some View {
        Text(String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased())
            .font(.system(size: size * 0.49, weight: .regular, design: .default)).foregroundStyle(Palette.onAccent)
            .frame(width: size, height: size)
            .background(LinearGradient(colors: [tint.opacity(0.88), tint], startPoint: .topLeading, endPoint: .bottomTrailing), in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
            .overlay(Circle().strokeBorder(Color.black.opacity(0.04), lineWidth: 0.5).padding(1))
            .shadow(color: tint.opacity(0.12), radius: 4, y: 2).accessibilityHidden(true)
    }
}
struct StatusPill: View {
    let text: String
    var active = false
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(active ? Palette.sage : Palette.dim).frame(width: 4, height: 4)
            Text(text).font(.system(size: 10, weight: .medium))
        }.foregroundStyle(active ? Palette.sage : Palette.dim)
            .padding(.horizontal, 8).padding(.vertical, 4).background(active ? Palette.sageSurface : Palette.inset, in: Capsule())
    }
}

/// Vector artwork keeps the layered account motif crisp at every scale.
struct PTPortal: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.18))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - rect.height * 0.16))
            p.closeSubpath()
        }
    }
}
struct AccountArtwork: View {
    var active = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var floating = false
    var body: some View {
        Image("PTArtwork").resizable().interpolation(.high).scaledToFit()
            .frame(width: 225, height: 220)
            .offset(y: active && floating && !reduced ? -3 : 0)
            .accessibilityHidden(true)
            .onAppear { floating = true }
            .animation(active && !reduced ? .easeInOut(duration: 2.7).repeatForever(autoreverses: true) : nil, value: floating)
    }
}

struct SheetLayout<Content: View>: View {
    let eyebrow: String
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Eyebrow(text: eyebrow, color: Palette.accent)
                Text(title).font(.system(size: 21, weight: .medium, design: .default)).tracking(-0.4).fixedSize(horizontal: false, vertical: true)
                if let subtitle { Text(subtitle).font(.system(size: 12)).foregroundStyle(Palette.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
            }
            content()
        }.font(.system(size: 12)).foregroundStyle(Palette.ink).padding(28).frame(width: 490).fixedSize(horizontal: false, vertical: true)
            .background(PaperBackground()).tint(Palette.accent)
    }
}
struct Panel<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        content().padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface.opacity(0.8), in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.line, lineWidth: 0.8))
    }
}
struct SheetFooter<Actions: View>: View {
    @ViewBuilder let actions: () -> Actions
    var body: some View {
        VStack(spacing: 16) { Rectangle().fill(Palette.line.opacity(0.65)).frame(height: 0.6); HStack { actions() } }.padding(.top, 2)
    }
}
private struct FolderLocation: View {
    @EnvironmentObject private var store: ProfileStore
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder").font(.system(size: 18, weight: .light)).foregroundStyle(Palette.dim)
            Text(store.displayLocation).font(.system(size: 11)).lineLimit(1).truncationMode(.middle).help(store.profilesLocation)
            Spacer(minLength: 0)
            Button("Change") { store.chooseLocation() }.buttonStyle(LauncherButton()).disabled(store.busy)
        }
    }
}
private struct NameField: View {
    @Binding var name: String
    var label = "Profile name"
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(text: label)
            TextField("e.g. Personal, Work, Studio", text: $name).font(.system(size: 14)).textFieldStyle(.plain).padding(.horizontal, 12).frame(height: 38)
                .background(Palette.inset.opacity(0.7), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? Palette.accent.opacity(0.65) : Palette.line, lineWidth: 1))
                .focused($focused).accessibilityLabel(label)
        }.onAppear { focused = true }
    }
}
private struct SetupNote: View {
    @EnvironmentObject private var store: ProfileStore
    var body: some View {
        if !store.helperReady {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "lock.open").foregroundStyle(Palette.accent)
                Text("macOS will ask for folder access. We’ll take care of the setup.").lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }.font(.system(size: 11)).foregroundStyle(Palette.dim)
        }
    }
}
private struct ActivitySpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rotating = false
    var body: some View {
        ZStack {
            Circle().stroke(Palette.line, lineWidth: 1.5)
            Circle().trim(from: 0, to: 0.65).stroke(Palette.accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(rotating && !reduceMotion ? 360 : 0))
                .animation(reduceMotion ? nil : .linear(duration: 1.2).repeatForever(autoreverses: false), value: rotating)
        }.frame(width: 15, height: 15).onAppear { rotating = true }.accessibilityLabel("In progress")
    }
}
private struct OperationFeedback: View {
    @EnvironmentObject private var store: ProfileStore
    var body: some View {
        if store.busy {
            HStack(spacing: 10) {
                ActivitySpinner()
                Text(store.progress).font(.system(size: 12)).foregroundStyle(Palette.dim).lineSpacing(3)
            }
        }
        if let error = store.error {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 17)).foregroundStyle(Palette.accent)
                Text(error).font(.system(size: 11)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(Palette.dim).padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.peach.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.accent.opacity(0.2), lineWidth: 0.6))
        }
    }
}
struct AddProfileView: View {
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    var body: some View {
        PTFlowLayout(title: "New profile", provider: .claude, copying: false, stage: 1) {
            Text("Name your profile").font(.system(size: 17, weight: .medium))
            Panel { HStack(spacing: 17) { PTProviderGlyph(provider: .claude).frame(width: 30, height: 42); NameField(name: $name) } }
            VStack(alignment: .leading, spacing: 10) { Eyebrow(text: "New home"); FolderLocation() }
            SetupNote()
            OperationFeedback()
            SheetFooter {
                Button("Cancel") { store.error = nil; dismiss() }.buttonStyle(LauncherButton()).keyboardShortcut(.cancelAction)
                Spacer()
                Button { Task { await store.add(name: name) } } label: { ActionLabel(text: "Create & open") }
                    .buttonStyle(LauncherButton(.primary)).keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.disabled(store.busy).interactiveDismissDisabled(store.busy)
    }
}
private struct AssuranceRow: View {
    let title: String
    let detail: String
    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.sage)
                .frame(width: 23, height: 23).background(Palette.sageSurface, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(Palette.dim).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
private struct CopyArtwork: View {
    var body: some View {
        HStack(spacing: 13) {
            miniCard(label: "Current Claude", color: Palette.avatarColors[2])
            Image(systemName: "arrow.right").font(.system(size: 15, weight: .light)).foregroundStyle(Palette.accent)
            miniCard(label: "Your new profile", color: Palette.avatarColors[1])
        }.accessibilityHidden(true)
    }
    private func miniCard(label: String, color: Color) -> some View {
        HStack(spacing: 9) { PTProviderGlyph(provider: .claude).frame(width: 18, height: 25); Text(label).font(.system(size: 10, weight: .medium)) }
            .padding(12).frame(maxWidth: .infinity).background(Palette.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.line, lineWidth: 0.7)).shadow(color: Palette.shadow.opacity(0.5), radius: 5, y: 3)
    }
}
struct MigrationView: View {
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var stage: Int {
        if store.progress.contains("Verifying") { return 2 }
        if store.progress.contains("Copying") { return 1 }
        return 0
    }
    var body: some View {
        PTFlowLayout(title: "Copy existing profile", provider: .claude, copying: true, stage: store.busy ? stage + 1 : 0) {
            Text(store.busy ? "Copying your saved work" : "Bring your Claude profile").font(.system(size: 17, weight: .medium))
            if store.busy {
                VStack(spacing: 21) {
                    AccountArtwork(active: true).padding(.vertical, -10)
                    HStack(spacing: 0) {
                        ForEach(0..<3) { index in
                            if index > 0 { Rectangle().fill(index <= stage ? Palette.accent.opacity(0.5) : Palette.line).frame(height: 1).padding(.horizontal, 7) }
                            HStack(spacing: 6) {
                                ZStack {
                                    Circle().fill(index == stage ? Palette.accent : index < stage ? Palette.sageSurface : Palette.inset)
                                    if index < stage { Image(systemName: "checkmark").font(.system(size: 10, weight: .medium)).foregroundStyle(Palette.sage) }
                                    else { Text("\(index + 1)").font(.system(size: 10, weight: .medium)).foregroundStyle(index == stage ? Palette.onAccent : Palette.dim) }
                                }.frame(width: 25, height: 25)
                                Text(["Prepare", "Copy", "Verify"][index]).font(.system(size: 11, weight: index == stage ? .medium : .regular)).foregroundStyle(index == stage ? Palette.ink : Palette.dim)
                            }.fixedSize()
                        }
                    }
                    OperationFeedback()
                    Text("Your original Claude stays open.").font(.system(size: 11)).foregroundStyle(Palette.dim)
                }.frame(maxWidth: .infinity).padding(.vertical, 8)
            } else {
                CopyArtwork()
                VStack(alignment: .leading, spacing: 15) {
                    AssuranceRow(title: "Saved data, checked", detail: "We verify the copied files before opening your profile.")
                    AssuranceRow(title: "Original stays open", detail: "Your current Claude and its files stay where they are.")
                    AssuranceRow(title: "Named from your account", detail: "We’ll use your email or name. Rename it anytime.")
                }
                VStack(alignment: .leading, spacing: 10) { Eyebrow(text: "New profile location"); FolderLocation() }
                SetupNote()
                Label("Claude may ask you to sign in again.", systemImage: "info.circle").font(.system(size: 11)).foregroundStyle(Palette.dim)
                OperationFeedback()
                SheetFooter {
                    Button("Not now") { store.error = nil; dismiss() }.buttonStyle(LauncherButton()).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button { Task { await store.migrate() } } label: { ActionLabel(text: "Copy & open") }.buttonStyle(LauncherButton(.primary)).keyboardShortcut(.defaultAction)
                }
            }
        }.interactiveDismissDisabled(store.busy)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: store.busy)
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85), value: stage)
    }
}
struct ClaudeDesktopView: View {
    @ObservedObject var desktop: ClaudeDesktop
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var missing: Bool { desktop.installed == nil }
    var body: some View {
        SheetLayout(eyebrow: "Claude Desktop", title: missing ? "Bring Claude home." : "Keep Claude up to date.", subtitle: "The official Claude app, ready for all your profiles.") {
            Panel {
                VStack(alignment: .leading, spacing: 12) {
                  HStack(spacing: 15) {
                    Image(systemName: "shippingbox").font(.system(size: 26, weight: .light)).foregroundStyle(Palette.accent)
                        .frame(width: 56, height: 56).background(Palette.peach.opacity(0.3), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Claude Desktop").font(.system(size: 16, design: .default))
                        Text(desktop.installations.isEmpty ? "No verified installation found" : "\(desktop.installations.count) discovered cop\(desktop.installations.count == 1 ? "y" : "ies") · Checked together").font(.system(size: 11)).foregroundStyle(Palette.dim)
                    }
                    Spacer()
                  }
                  ForEach(desktop.installations, id: \.url) { copy in
                      HStack(alignment: .top) {
                          Text(copy.url.path.replacingOccurrences(of: ProfileStore.realHome.path + "/", with: "~/")).lineLimit(2).textSelection(.enabled)
                          Spacer()
                          Text(copy.version).monospacedDigit()
                          if desktop.outdatedInstallations.contains(copy) { Text("Update").foregroundStyle(Palette.accent) }
                      }.font(.system(size: 10)).foregroundStyle(Palette.dim)
                  }
                  ForEach(desktop.unverifiedInstallations, id: \.self) { path in
                      Text("Version unavailable · \(path.path)").font(.system(size: 10)).foregroundStyle(Palette.accent).textSelection(.enabled)
                  }
                }
            }
            Text("PT Launcher checks for updates every hour while it’s open. Downloads are verified with the vendor’s signature and macOS, and nothing installs until you choose.").font(.system(size: 11)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                switch desktop.phase {
                case .checking:
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Checking with Claude…") }
                case .downloading:
                    HStack { Text("Downloading Claude…"); Spacer(); if let value = desktop.fraction { Text("\(Int(value * 100))%").monospacedDigit() } }
                    ProgressView(value: desktop.fraction).tint(Palette.accent)
                    Text("You can keep using your profiles while the download finishes.").font(.system(size: 11)).foregroundStyle(Palette.dim)
                case .verifying:
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Verifying the official Claude app…") }
                case .ready:
                    Text("Ready to install\(desktop.release.map { " version \($0.version)" } ?? "").").font(.system(size: 15, weight: .medium, design: .default))
                    Text("The verified download is ready. Choose Install below to update the older copies listed above. Your profiles stay in place.")
                    if desktop.runningCount > 0 {
                        Text("\(desktop.runningCount) Claude instance\(desktop.runningCount == 1 ? " is" : "s are") open. Finish any active work first. Continue below to close them normally and install.")
                            .padding(12).background(Palette.peach.opacity(0.22), in: RoundedRectangle(cornerRadius: 10))
                    }
                case .installing:
                    HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Updating Claude copies…") }
                    if let path = desktop.installingPath { Text(path).font(.system(size: 10)) }
                    Text("We’ll verify each discovered copy before finishing.")
                case .installed:
                    Label("Discovered Claude copies are ready.", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.sage)
                    Text("You can now open your profiles or bring your existing setup into Launcher.")
                case .idle:
                    if desktop.updateAvailable, let release = desktop.release {
                        Text("Version \(release.version) is available.").font(.system(size: 16, design: .default))
                        Text("One download updates older copies in Applications. Library copies move there before installation. Choose when to close Claude and install.")
                    } else if desktop.isCurrent {
                        Label("Discovered desktop copies are up to date.", systemImage: "checkmark.circle.fill").foregroundStyle(Palette.sage)
                        Text("You can check again whenever you like.")
                    } else if desktop.unknownVersion || !desktop.unverifiedInstallations.isEmpty {
                        Text("A Claude copy’s version could not be read. Open that copy to check its version before updating.")
                    } else {
                        Text(missing ? "We’ll download and verify Claude, then install it in Applications. Each profile gets its own named app copy there. Profile data stays in your chosen library." : "Available updates download in the background when automatic downloads are enabled. Installation always waits for your approval.")
                    }
                }
            }.font(.system(size: 12)).foregroundStyle(Palette.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if let message = desktop.failure {
                Text(message).font(.system(size: 11)).foregroundStyle(Palette.accent).fixedSize(horizontal: false, vertical: true)
                Button("Official download page") { desktop.officialDownloads() }.buttonStyle(LauncherButton())
            }
            OperationFeedback()
            SheetFooter {
                Button("Done") { store.error = nil; dismiss() }.buttonStyle(LauncherButton()).keyboardShortcut(.cancelAction)
                if desktop.working { Button("Cancel download") { desktop.cancel() }.buttonStyle(LauncherButton()) }
                Spacer()
                if desktop.phase == .ready {
                    Button("Discard download") { desktop.discardDownload() }.buttonStyle(LauncherButton()).disabled(store.busy)
                    Button(desktop.runningCount > 0 ? "Close Claude & install" : missing ? "Install Claude" : "Install update") {
                        let allowClosing = desktop.runningCount > 0
                        Task { await store.continueClaudeInstaller(allowClosing: allowClosing) }
                    }
                        .buttonStyle(LauncherButton(.primary)).disabled(store.busy || store.actions.busy)
                } else if desktop.phase == .idle {
                    if missing || desktop.updateAvailable {
                        Button(missing ? "Download Claude" : "Download update") { store.downloadClaude() }.buttonStyle(LauncherButton(.primary))
                    } else { Button("Check now") { desktop.check() }.buttonStyle(LauncherButton(.primary)) }
                }
            }
        }.onAppear { desktop.refresh() }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: desktop.phase)
    }
}
struct RenameView: View {
    let profile: Profile
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    var body: some View {
        SheetLayout(eyebrow: "Your profile", title: "A name that feels right.", subtitle: "Make this account easy to spot.") {
            Panel { HStack(spacing: 17) { Monogram(name: name.isEmpty ? "?" : name, size: 54); NameField(name: $name) } }
            SheetFooter {
                Button("Cancel") { dismiss() }.buttonStyle(LauncherButton()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save name") { store.rename(profile, to: name); dismiss() }.buttonStyle(LauncherButton(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.onAppear { name = profile.name }
    }
}
private struct RemoveProfileView: View {
    let profile: Profile
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SheetLayout(eyebrow: "Remove from launcher", title: "Keep the files. Clear the list.",
                    subtitle: "“\(profile.name)” will be removed from this launcher. Its files and any open Claude window stay available.") {
            SheetFooter {
                Button("Keep profile") { dismiss() }.buttonStyle(LauncherButton()).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Remove from list") { store.remove(profile); dismiss() }.buttonStyle(LauncherButton(.primary))
            }
        }
    }
}
private struct FailureView: View {
    let message: String
    @EnvironmentObject private var store: ProfileStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SheetLayout(eyebrow: "Needs a moment", title: "Couldn’t finish this time.") {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "exclamationmark").font(.system(size: 19, weight: .light)).foregroundStyle(Palette.accent)
                    .frame(width: 42, height: 42).background(Palette.peach.opacity(0.5), in: Circle())
                Text(message).font(.system(size: 12)).foregroundStyle(Palette.dim).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            SheetFooter {
                Spacer()
                Button("Got it") { store.error = nil; dismiss() }.buttonStyle(LauncherButton(.secondary)).keyboardShortcut(.defaultAction)
            }
        }
    }
}
