import AppKit
import SwiftUI

private enum CodexAppearance: String, CaseIterable {
  case system, light, dark
  var symbol: String {
    switch self {
    case .system: "circle.lefthalf.filled"
    case .light: "sun.max"
    case .dark: "moon"
    }
  }
  var native: NSAppearance? {
    switch self {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
  }
  var scheme: ColorScheme? {
    switch self {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }
}
enum CodexPalette {
  static let background = Palette.paper
  static let surface = Palette.surface
  static let inset = Palette.inset
  static let ink = Palette.ink
  static let muted = Palette.dim
  static let border = Palette.line
  static let accent = Palette.accent
  static let onAccent = Palette.onAccent
  static let paneGraphite = Palette.sand
  static let paneFrost = Palette.softSage
  static let paneMint = Palette.softSage
  static let amber = Palette.accent
}
private struct CodexLauncherButton: ButtonStyle {
  var prominent = false
  @Environment(\.isEnabled) var enabled
  @Environment(\.accessibilityReduceMotion) var reduced
  @State var hover = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 12, weight: .medium)).padding(.horizontal, 13).frame(
      minHeight: 33
    )
    .foregroundStyle(prominent ? CodexPalette.onAccent : CodexPalette.ink)
    .background(
      LinearGradient(
        colors: [
          prominent ? CodexPalette.accent : hover ? CodexPalette.inset : CodexPalette.surface,
          prominent ? CodexPalette.accent.opacity(0.91) : CodexPalette.surface.opacity(0.65),
        ], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 9)
    )
    .shadow(color: .black.opacity(prominent ? 0.09 : 0.02), radius: hover ? 6 : 2, y: hover ? 3 : 1)
    .overlay(
      RoundedRectangle(cornerRadius: 9).strokeBorder(
        prominent ? .clear : CodexPalette.border, lineWidth: 1)
    )
    .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
    .scaleEffect(configuration.isPressed && !reduced ? 0.98 : 1)
    .animation(reduced ? nil : .easeOut(duration: 0.16), value: configuration.isPressed).onHover {
      hover = $0
    }
  }
}
private struct Mark: View {
  var size: CGFloat = 25
  var body: some View { CodexBrandMark(size: size) }
}
private struct CodexEyebrow: View {
  let text: String
  var body: some View {
    Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1.6)
      .foregroundStyle(CodexPalette.muted)
  }
}
struct CodexSheetContent: View {
  @ObservedObject var store: CodexProfileStore
  let sheet: CodexProfileSheet
  @State private var name = ""
  @State private var details = false
  @AppStorage("appearance") private var appearance = CodexAppearance.system.rawValue
  @Environment(\.dismiss) private var dismiss
  @FocusState private var nameFocused: Bool
  var title: String {
    switch sheet {
    case .add: "Name your profile"
    case .migrate: "Bring your Codex profile"
    case .settings: "Just how you like it."
    case .updates: store.desktop.installed == nil ? "Bring Codex home." : "Keep Codex up to date."
    }
  }
  var body: some View {
    Group {
      if sheet == .add || sheet == .migrate {
        PTFlowLayout(title: sheet == .add ? "New profile" : "Copy existing profile", provider: .codex, copying: sheet == .migrate, stage: sheet == .add ? 1 : store.busy ? 1 : 0) { contents }
      } else {
        contents.padding(26).frame(width: 490).background(PaperBackground())
      }
    }.foregroundStyle(CodexPalette.ink).interactiveDismissDisabled(store.busy)
      .onAppear { name = sheet == .migrate ? "My Codex" : ""; nameFocused = true }
  }
  private var contents: some View {
    VStack(alignment: .leading, spacing: 18) {
      if store.busy && sheet == .migrate {
        migrationProgress
      } else {
        VStack(alignment: .leading, spacing: 9) {
          Text(title).font(.system(size: 17, weight: .medium)).tracking(-0.8)
          Text(subtitle).font(.system(size: 12)).foregroundStyle(CodexPalette.muted).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
        }
        switch sheet {
        case .add: add
        case .migrate: migrate
        case .settings: settings
        case .updates: updates
        }
        if store.busy {
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(store.progress).font(.system(size: 12))
          }
        }
      }
      if let error = store.error {
        HStack(alignment: .top, spacing: 9) {
          Image(systemName: "exclamationmark.triangle").foregroundStyle(CodexPalette.amber)
          Text(error).font(.system(size: 11)).foregroundStyle(CodexPalette.muted).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }.padding(12).background(CodexPalette.amber.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
      }
    }
  }
  private var subtitle: String {
    switch sheet {
    case .add: "Give your next account a name and a home."
    case .migrate: "Bring your saved conversations and settings into a profile of their own."
    case .settings: "A few things to make your accounts feel at home."
    case .updates: "The official Codex app, ready for all your profiles."
    }
  }
  private var nameField: some View {
    HStack(spacing: 16) {
      PTProviderGlyph(provider: .codex).frame(width: 30, height: 42)
      VStack(alignment: .leading, spacing: 8) {
        CodexEyebrow(text: "PROFILE NAME")
        TextField("Personal, Work, Studio…", text: $name).textFieldStyle(.plain).font(
          .system(size: 14)
        ).padding(11).background(CodexPalette.inset.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
          .overlay(
            RoundedRectangle(cornerRadius: 8).strokeBorder(
              nameFocused ? CodexPalette.accent.opacity(0.7) : CodexPalette.border, lineWidth: 1)
          ).focused($nameFocused)
      }
    }.padding(16).background(CodexPalette.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 13))
      .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(CodexPalette.border, lineWidth: 0.8))
      .disabled(store.busy)
  }
  private var location: some View {
    HStack(spacing: 10) {
      Image(systemName: "folder").font(.system(size: 17, weight: .light)).foregroundStyle(
        CodexPalette.muted)
      Text(store.displayLocation).font(.system(size: 11)).lineLimit(2).textSelection(.enabled)
      Spacer()
      Button("Change") { store.chooseLibrary() }.buttonStyle(CodexLauncherButton()).disabled(store.busy)
    }
  }
  private var add: some View {
    VStack(alignment: .leading, spacing: 22) {
      nameField
      VStack(alignment: .leading, spacing: 12) {
        CodexEyebrow(text: "NEW HOME")
        location
      }
      Text("Codex will open for sign-in. Each profile keeps its own account and saved work.").font(
        .system(size: 11)
      ).foregroundStyle(CodexPalette.muted).fixedSize(horizontal: false, vertical: true)
      divider
      HStack {
        Button("Cancel") { dismiss() }.buttonStyle(CodexLauncherButton()).keyboardShortcut(.cancelAction)
        Spacer()
        Button {
          store.create(name: name)
        } label: {
          Label("Create & open", systemImage: "arrow.up.right")
        }.buttonStyle(CodexLauncherButton(prominent: true)).keyboardShortcut(.defaultAction).disabled(
          name.trimmingCharacters(in: .whitespaces).isEmpty)
      }.disabled(store.busy)
    }
  }
  private var migrate: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 14) {
        transferCard("Current Codex", initial: "C")
        Image(systemName: "arrow.right").font(.system(size: 18, weight: .light)).foregroundStyle(
          CodexPalette.accent)
        transferCard(name, initial: "C")
      }
      Text("Named from your account when available. Rename it anytime.").font(.system(size: 11)).foregroundStyle(Palette.dim)
      VStack(alignment: .leading, spacing: 12) {
        info("Originals preserved", "Your current Codex and every original file stay in place.")
        info("Saved history, verified", "Your conversations and settings are copied and checked.")
        info(
          "Account brought along",
          "We’ll use your saved sign-in when available. Codex may ask you to sign in again.")
      }
      PTDisclosure("What comes with the copy?", isExpanded: $details) {
        Text(
          "The copy reflects saved data during migration. Later turns don’t sync. Desktop browser state starts fresh. Worktrees get independent Git data; external project folders remain shared. Queued work and schedules stay inactive."
        ).font(.system(size: 11)).foregroundStyle(CodexPalette.muted).lineSpacing(3).fixedSize(
          horizontal: false, vertical: true
        ).padding(.top, 7)
      }.font(.system(size: 11)).foregroundStyle(CodexPalette.muted)
      divider
      HStack {
        Button("Not now") { dismiss() }.buttonStyle(CodexLauncherButton()).keyboardShortcut(
          .cancelAction)
        Spacer()
        Button {
          store.migrate(name: name)
        } label: {
          Label("Choose & copy", systemImage: "arrow.up.right")
        }.buttonStyle(CodexLauncherButton(prominent: true)).keyboardShortcut(.defaultAction)
      }.disabled(store.busy)
    }
  }
  private func transferCard(_ title: String, initial: String) -> some View {
    HStack(spacing: 9) {
      PTProviderGlyph(provider: .codex).frame(width: 18, height: 25)
      Text(title.isEmpty ? "New profile" : title).font(.system(size: 11, weight: .medium))
        .lineLimit(1)
    }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(
      CodexPalette.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: 11)
    ).overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(CodexPalette.border, lineWidth: 0.8))
  }
  private var migrationProgress: some View {
    HStack(spacing: 7) {
      AccountArtwork(active: true)
      VStack(alignment: .leading, spacing: 15) {
        Text("Making room\nfor your Codex.").font(.system(size: 24, weight: .semibold)).tracking(
          -0.6)
        HStack(spacing: 8) {
          stage("Prepare", number: 1, complete: true)
          stage(
            "Copy", number: 2,
            complete: store.progress.contains("Verified") || store.progress.contains("Reconnecting")
          )
          stage("Verify", number: 3, complete: store.progress.contains("Verified"))
        }
        Text(store.progress).font(.system(size: 11)).foregroundStyle(CodexPalette.muted).fixedSize(
          horizontal: false, vertical: true)
        Text("Your original Codex stays open.").font(.system(size: 10)).foregroundStyle(
          CodexPalette.muted)
      }
    }.padding(.vertical, 15)
  }
  private func stage(_ title: String, number: Int, complete: Bool) -> some View {
    VStack(spacing: 7) {
      ZStack {
        Circle().fill(complete ? CodexPalette.accent.opacity(0.15) : CodexPalette.inset).frame(
          width: 24, height: 24)
        if complete {
          Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(
            CodexPalette.accent)
        } else if number == 2 {
          ProgressView().controlSize(.mini)
        } else {
          Text(String(number)).font(.system(size: 10)).foregroundStyle(CodexPalette.muted)
        }
      }
      Text(title).font(.system(size: 9)).foregroundStyle(CodexPalette.muted)
    }
  }
  private var settings: some View {
    VStack(alignment: .leading, spacing: 13) {
      settingPanel {
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text("Appearance").font(.system(size: 13, weight: .semibold))
            Text("Make yourself at home.").font(.system(size: 11)).foregroundStyle(CodexPalette.muted)
          }
          Spacer()
          HStack(spacing: 3) {
            ForEach(CodexAppearance.allCases, id: \.rawValue) { a in
              Button {
                appearance = a.rawValue
              } label: {
                VStack(spacing: 5) {
                  Image(systemName: a.symbol).font(.system(size: 15))
                  Text(a.rawValue.capitalized).font(.system(size: 9))
                }.frame(width: 48, height: 47).foregroundStyle(
                  appearance == a.rawValue ? CodexPalette.accent : CodexPalette.muted
                ).background(
                  appearance == a.rawValue ? CodexPalette.accent.opacity(0.09) : .clear,
                  in: RoundedRectangle(cornerRadius: 8)
                ).overlay(
                  RoundedRectangle(cornerRadius: 8).strokeBorder(
                    appearance == a.rawValue ? CodexPalette.accent.opacity(0.3) : .clear, lineWidth: 0.7)
                )
              }.buttonStyle(.plain).accessibilityAddTraits(
                appearance == a.rawValue ? .isSelected : [])
            }
          }
        }
      }
      settingPanel {
        VStack(alignment: .leading, spacing: 13) {
          Text("Launcher folder").font(.system(size: 13, weight: .semibold))
          location
          Text("Your profiles stay visible in their own named folders.").font(.system(size: 11))
            .foregroundStyle(CodexPalette.muted).fixedSize(horizontal: false, vertical: true)
        }
      }
      Button {
        store.sheet = .migrate
      } label: {
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text("Bring an existing Codex").font(.system(size: 13, weight: .semibold))
            Text("Your familiar setup, copied into a profile.").font(.system(size: 11))
              .foregroundStyle(CodexPalette.muted)
          }
          Spacer()
          Image(systemName: "arrow.up.right").foregroundStyle(CodexPalette.accent)
        }.padding(16).background(
          CodexPalette.paneMint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12)
        ).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CodexPalette.border, lineWidth: 0.8))
      }.buttonStyle(.plain)
      divider.padding(.top, 5)
      HStack {
        CodexBrandMark(size: 22)
        #if APP_STORE
          Text("1.0 · App Store edition").font(.system(size: 10)).foregroundStyle(CodexPalette.muted)
        #else
          Text("PT Launcher 1.0").font(.system(size: 10)).foregroundStyle(CodexPalette.muted)
        #endif
        Spacer()
        Button("Support") {
          NSWorkspace.shared.open(URL(string: "https://pt-launcher.ldev.cloud/support/")!)
        }.buttonStyle(CodexLauncherButton())
        Button("Done") { dismiss() }.buttonStyle(CodexLauncherButton(prominent: true)).keyboardShortcut(
          .cancelAction)
      }
    }
  }
  private func settingPanel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    content().padding(16).frame(maxWidth: .infinity, alignment: .leading).background(
      CodexPalette.surface.opacity(0.45), in: RoundedRectangle(cornerRadius: 12)
    ).overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CodexPalette.border, lineWidth: 0.8))
  }
  private var updates: some View {
    VStack(alignment: .leading, spacing: 18) {
      settingPanel {
        HStack(spacing: 15) {
          CodexBrandMark(size: 40)
          VStack(alignment: .leading, spacing: 6) {
            Text(store.desktopHomeStatus).font(.system(size: 18, weight: .semibold))
            Text(
              store.desktop.installed.map { "Codex \($0.version)" }
                ?? "The official app is not installed."
            ).font(.system(size: 11)).foregroundStyle(CodexPalette.muted)
            if let release = store.desktop.release {
              Text("Public release · \(release.version)").font(.system(size: 10)).foregroundStyle(
                CodexPalette.muted)
            }
          }
          Spacer()
        }
      }
      if !store.desktop.installations.isEmpty || !store.desktop.unverifiedInstallations.isEmpty {
        Text("\(store.desktop.installations.count + store.desktop.unverifiedInstallations.count) discovered copies").font(.system(size: 11, weight: .medium))
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(store.desktop.installations, id: \.url) { copy in
              VStack(alignment: .leading, spacing: 3) {
                Text("\(copy.url.lastPathComponent) · \(copy.version) (\(copy.build))").font(.system(size: 11, weight: .medium))
                Text(copy.url.path).font(.system(size: 10)).foregroundStyle(CodexPalette.muted).lineLimit(2).textSelection(.enabled)
              }.frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(store.desktop.unverifiedInstallations, id: \.self) { path in
              Text("Version unavailable · \(path.path)").font(.system(size: 11)).foregroundStyle(CodexPalette.amber).lineLimit(3)
            }
          }
        }.frame(height: min(180, CGFloat(store.desktop.installations.count + store.desktop.unverifiedInstallations.count) * 52))
        }
      Text(updateExplanation).font(.system(size: 12)).foregroundStyle(CodexPalette.muted).lineSpacing(3)
        .fixedSize(
          horizontal: false, vertical: true)
        if store.desktop.updateAvailable || store.desktop.installed == nil {
          info(
            "Update discovered copies together",
            "One download updates every older copy in Applications. Library copies move there first; profile data stays in place. Open Codex windows close only after you approve."
          )
        }
      PTDisclosure("Release and compatibility details", isExpanded: $details) {
        Text(
          "Public feed checks don’t establish managed or staged update eligibility; Codex’s own updater is authoritative for organization policies. The desktop profile override is undocumented, so compatibility should be rechecked after vendor updates."
        ).font(.system(size: 11)).foregroundStyle(CodexPalette.muted).fixedSize(
          horizontal: false, vertical: true
        ).padding(.top, 7)
      }.font(.system(size: 11)).foregroundStyle(CodexPalette.muted)
      if let failure = store.desktop.failure {
        Text(failure).font(.system(size: 11)).foregroundStyle(CodexPalette.amber).fixedSize(
          horizontal: false, vertical: true)
      }
      if store.desktop.downloading {
        ProgressView(value: store.desktop.fraction)
        Text("You can close this panel and keep using your profiles. We’ll ask before installing.").font(.system(size: 11)).foregroundStyle(CodexPalette.muted)
      }
      divider
      HStack {
        Button("Done") { dismiss() }.buttonStyle(CodexLauncherButton()).keyboardShortcut(.cancelAction)
        Button("Check now") { Task { await store.desktop.check(force: true) } }.buttonStyle(
          CodexLauncherButton()
        ).disabled(store.desktop.checking || store.desktop.hasPendingDownload)
        Spacer()
        if store.desktop.downloading {
          Button("Cancel download") { store.desktop.cancelDownload() }.buttonStyle(CodexLauncherButton())
        } else if store.desktop.readyToInstall {
          Button("Discard download") { store.desktop.discardDownload() }.buttonStyle(CodexLauncherButton()).disabled(store.desktop.installing)
          Button(store.desktop.runningCount > 0 ? "Close Codex & install" : store.desktop.installed == nil ? "Install Codex" : "Install update") {
            store.installCodex(allowClosing: store.desktop.runningCount > 0)
          }
            .buttonStyle(CodexLauncherButton(prominent: true)).disabled(store.busy || store.actions.busy || store.desktop.installing)
        } else if store.desktop.updateAvailable || store.desktop.installed == nil {
          Button(store.desktop.installed == nil ? "Download Codex" : "Download update") { store.downloadCodex() }.buttonStyle(CodexLauncherButton(prominent: true)).disabled(store.desktop.checking || store.desktop.installing)
        }
      }
    }
  }
  private var divider: some View { Rectangle().fill(CodexPalette.border).frame(height: 0.7) }
  private var updateExplanation: String {
    "PT Launcher checks for updates every hour while it’s open. Downloads are verified with the vendor’s signature and macOS, and nothing installs until you choose."
  }

  private func info(_ title: String, _ detail: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: "checkmark").font(.system(size: 11, weight: .medium)).foregroundStyle(
        CodexPalette.accent
      ).frame(width: 24, height: 24).background(CodexPalette.accent.opacity(0.09), in: Circle())
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.system(size: 12, weight: .semibold))
        Text(detail).font(.system(size: 11)).foregroundStyle(CodexPalette.muted).lineSpacing(2)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
private struct CodexRenameSheet: View {
  @ObservedObject var store: CodexProfileStore
  let profile: CodexProfile
  @State private var name = ""
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      CodexEyebrow(text: "PROFILE NAME")
      HStack(spacing: 14) {
        AccountAvatar(name: name.isEmpty ? profile.name : name, size: 46)
        Text("A name that feels right.").font(.system(size: 23, weight: .semibold)).tracking(-0.7)
      }
      TextField("Profile name", text: $name).textFieldStyle(.plain).font(.system(size: 14)).padding(
        12
      ).background(CodexPalette.surface, in: RoundedRectangle(cornerRadius: 9)).overlay(
        RoundedRectangle(cornerRadius: 9).strokeBorder(CodexPalette.border, lineWidth: 1))
      Text(
        "The display name changes. Its folder stays in place so your saved paths keep working."
      ).font(.system(size: 11)).foregroundStyle(CodexPalette.muted).fixedSize(
        horizontal: false, vertical: true)
      HStack {
        Button("Cancel") { dismiss() }.buttonStyle(CodexLauncherButton()).keyboardShortcut(.cancelAction)
        Spacer()
        Button("Rename") {
          store.rename(profile.id, to: name)
          if store.error == nil { dismiss() }
        }.buttonStyle(CodexLauncherButton(prominent: true)).keyboardShortcut(.defaultAction)
      }
      if let error = store.error {
        Text(error).font(.system(size: 11)).foregroundStyle(CodexPalette.amber)
      }
    }.padding(27).frame(width: 420).background(CodexPalette.background).foregroundStyle(CodexPalette.ink)
      .onAppear {
        name = profile.name
        store.error = nil
      }
  }
}
