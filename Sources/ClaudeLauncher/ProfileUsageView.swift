import SwiftUI

struct ProfileUsageView: View {
    let state: ProfileUsageState
    let provider: PTProvider
    let refreshing: Bool
    let refresh: () -> Void
    var signIn: () -> Void = {}
    @State private var showingDetails = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            VStack(alignment: .leading, spacing: 7) {
                if case .available(let snapshot) = state {
                    HStack(alignment: .top, spacing: 20) {
                        ForEach(Array(snapshot.windows.prefix(2))) { window in
                            meter(window, stale: snapshot.isStale(at: context.date), now: context.date)
                        }
                    }
                }
                HStack(spacing: 5) {
                    if case .available(let snapshot) = state {
                        Image(systemName: snapshot.isStale(at: context.date) ? "clock" : "chart.bar.xaxis")
                        Text((refreshing ? "Refreshing… · " : "") + "Last checked " + age(snapshot.capturedAt, now: context.date))
                            .help("Last reported account limits. They refresh every five minutes while Launcher is running.")
                        if snapshot.windows.count > 2 { Text("· +\(snapshot.windows.count - 2) limits") }
                    } else if case .requiresSignIn = state {
                        Text("Usage appears after you sign in to Claude in this profile")
                    } else if case .requiresDesktopAccess = state {
                        Text("Allow access to desktop usage")
                        if !refreshing { Button("Allow usage", action: signIn).buttonStyle(.plain).foregroundStyle(Palette.accent).help("Allow macOS Keychain access to Claude Safe Storage to read this profile’s existing Claude session. No new sign-in.") }
                    } else if case .unavailable(let message) = state {
                        Image(systemName: "chart.bar.xaxis")
                        Text(refreshing ? "Checking usage…" : message).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button { showingDetails.toggle() } label: { Image(systemName: "info.circle").padding(3) }
                        .buttonStyle(.plain).accessibilityLabel("About \(provider.title) usage")
                        .popover(isPresented: $showingDetails, arrowEdge: .bottom) { details(now: context.date) }
                    if refreshing {
                        ProgressView().controlSize(.mini).frame(width: 17, height: 17).accessibilityLabel("Checking usage")
                    } else {
                        Button(action: refresh) { Image(systemName: "arrow.clockwise").padding(3) }
                            .buttonStyle(.plain).accessibilityLabel("Refresh \(provider.title) usage")
                            .help("Check current account limits. Brief cooldowns prevent excessive requests.")
                    }
                }.font(.system(size: 9)).foregroundStyle(Palette.dim)
            }
        }

    }

    private func meter(_ window: UsageWindow, stale: Bool, now: Date) -> some View {
        let resetPassed = window.hasReset(at: now)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(window.title).lineLimit(1)
                Spacer(minLength: 3)
                Text(resetPassed ? "Refresh due" : "\(window.remainingPercent)% left").fontWeight(.medium).monospacedDigit().fixedSize()
            }.font(.system(size: 10)).foregroundStyle(stale || resetPassed ? Palette.dim : Palette.ink)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.line.opacity(0.7))
                    if !resetPassed {
                        Capsule().fill(stale ? Palette.dim.opacity(0.45) : window.remainingPercent <= 20 ? Palette.adaptive(0xb66832, 0xedb075) : Palette.sage)
                            .frame(width: geometry.size.width * max(0, 100 - window.usedPercent) / 100)
                    }
                }
            }.frame(height: 3)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: window.usedPercent)
            Text(resetText(window, now: now))
                .font(.system(size: 9)).foregroundStyle(Palette.dim).lineLimit(1)
                .help(window.resetsAt?.formatted(date: .complete, time: .shortened) ?? "The provider hasn’t reported a reset time for this limit.")
        }.frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(window.title), \(resetPassed ? "reset reached" : "\(window.remainingPercent) percent remaining"). \(resetText(window, now: now))\(stale ? ". Last reported value" : "")")
    }

    private func details(now: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(provider.title) usage").font(.system(size: 13, weight: .semibold))
            Text(provider == .claude
                 ? "Read from Claude’s usage API using this profile’s existing desktop session. Account email and organization are verified before showing limits. macOS may require access to Claude Safe Storage; background checks never prompt. Session credentials stay in memory and are sent only to claude.ai. Checked every five minutes while Launcher is running, including in the background."
                 : "Read through the official Codex app. Checked every five minutes while Launcher is running, including in the background. These are account limits, shared across devices and profiles using the same account.")
                .font(.system(size: 11)).foregroundStyle(Palette.dim).fixedSize(horizontal: false, vertical: true)
            if case .available(let snapshot) = state {
                ForEach(snapshot.windows) { window in
                    VStack(alignment: .leading, spacing: 4) {
                        meter(window, stale: snapshot.isStale(at: now), now: now)
                        if let reset = window.resetsAt {
                            Text(reset.formatted(date: .abbreviated, time: .shortened)).font(.system(size: 9)).foregroundStyle(Palette.dim)
                        }
                    }
                }
                Text("Last successful check: " + snapshot.capturedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 10)).foregroundStyle(Palette.dim)
            }
            Text("No model requests or paid credits are used to check usage.").font(.system(size: 10)).foregroundStyle(Palette.dim)
        }.padding(18).frame(width: 300).foregroundStyle(Palette.ink).background(PaperBackground())
    }
    private func resetText(_ window: UsageWindow, now: Date) -> String {
        guard let reset = window.resetsAt else { return "Reset time not reported" }
        guard reset > now else { return refreshing ? "Reset reached · refreshing…" : "Reset reached · update due" }
        let format = DateFormatter()
        format.dateFormat = Calendar.current.isDate(reset, inSameDayAs: now) ? "HH:mm" : "EEE HH:mm"
        return "Resets " + format.string(from: reset) + " · " + countdown(reset.timeIntervalSince(now))
    }
    private func age(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        return seconds < 60 ? "just now" : interval(seconds) + " ago"
    }
    private func interval(_ seconds: TimeInterval) -> String {
        if seconds >= 86400 { return "\(Int(seconds / 86400))d" }
        if seconds >= 3600 { return "\(Int(seconds / 3600))h" }
        return "\(max(1, Int(seconds / 60)))m"
    }
    private func countdown(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(ceil(seconds / 60)))
        if minutes >= 1440 { return "\(minutes / 1440)d \((minutes % 1440) / 60)h" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes)m"
    }
}
