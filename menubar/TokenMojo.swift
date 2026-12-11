// TokenMojo — macOS menu bar companion for cctokmon.
// Reads the statusline bridge file (~/.claude/cctokmon-state.json) and shows
// rate-limit gauges in the menu bar, with a session dashboard in the dropdown.
import AppKit
import ServiceManagement
import SwiftUI

struct BridgeState: Decodable {
    struct Model: Decodable { let displayName: String? }
    struct Workspace: Decodable { let currentDir: String? }
    struct Cost: Decodable {
        let totalCostUsd: Double?
        let totalLinesAdded: Int?
        let totalLinesRemoved: Int?
    }
    struct ContextWindow: Decodable {
        let totalInputTokens: Int?
        let totalOutputTokens: Int?
        let contextWindowSize: Int?
        let usedPercentage: Double?
        let currentUsage: Usage?

        struct Usage: Decodable {
            let inputTokens: Int?
            let cacheCreationInputTokens: Int?
            let cacheReadInputTokens: Int?
        }

        /// Tokens in the context now: everything the last request sent.
        var usedTokens: Int? {
            currentUsage.map { ($0.inputTokens ?? 0) + ($0.cacheCreationInputTokens ?? 0) + ($0.cacheReadInputTokens ?? 0) }
        }

        // used_percentage does not track current_usage / context_window_size (63% reported for 95k of 1M),
        // so measure against the real window whenever the token counts are there.
        var windowPercent: Double? {
            guard let used = usedTokens, let size = contextWindowSize, size > 0 else { return usedPercentage }
            return Double(used) * 100 / Double(size)
        }
    }
    struct Limit: Decodable { let usedPercentage: Double?; let resetsAt: Double? }
    struct RateLimits: Decodable { let fiveHour: Limit?; let sevenDay: Limit? }

    let sessionId: String?
    let sessionName: String?
    let model: Model?
    let workspace: Workspace?
    let cost: Cost?
    let contextWindow: ContextWindow?
    let rateLimits: RateLimits?
    /// Terminal Claude Code runs in, added by cctokmon-statusline.sh to per-session files.
    let cctokmonTty: String?
    /// herdr pane Claude Code runs in, when it runs inside herdr.
    let cctokmonHerdr: HerdrPane?
    /// Process id of the Claude Code process, added by cctokmon-statusline.sh.
    let cctokmonPid: Int32?

    struct HerdrPane: Decodable {
        let pane: String
        let socket: String
        let bin: String
    }

    var displayTitle: String {
        sessionName ?? workspace?.currentDir.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Session"
    }
}

struct GlanceGauge {
    let label: String
    let percent: Double?
    let color: NSColor
}

/// Token count at which the context gauge turns red; 0 means off.
enum ContextAlert {
    static let defaultsKey = "contextAlertTokens"
    static let presets = [100_000, 150_000, 200_000, 300_000, 500_000, 800_000]
    static var tokens: Int { UserDefaults.standard.integer(forKey: defaultsKey) }
}

struct SessionCommand {
    let tty: String
    let herdr: BridgeState.HerdrPane?
    let command: String
    let title: String
}

struct SessionCommandError: LocalizedError {
    let errorDescription: String?
}

struct SessionSnapshot: Identifiable {
    let id: String
    let state: BridgeState
    let updated: Date
    let memoryBytes: UInt64?
}

final class MenuBarController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let stateURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CCTOKMON_STATE_FILE"]
        ?? NSHomeDirectory() + "/.claude/cctokmon-state.json")
    private let sessionsURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CCTOKMON_SESSIONS_DIR"]
        ?? NSHomeDirectory() + "/.claude/cctokmon-sessions")
    private var timer: Timer?
    private var popOut: NSPanel?
    private var popOutView: NSHostingView<DashboardPanel>?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refreshGlance()
        // The bridge replaces the file via rename, so poll rather than watch the inode.
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refreshGlance() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let sessions = loadSessions()
        switch loadState() {
        case .failure(let error):
            menu.addItem(NSMenuItem(title: error.localizedDescription, action: nil, keyEquivalent: ""))
        case .success(let (state, updated)):
            let panel = NSHostingView(rootView: DashboardPanel(state: state, updated: updated, sessions: sessions))
            panel.frame.size = panel.fittingSize
            let item = NSMenuItem()
            item.view = panel
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let popOutItem = NSMenuItem(title: "Pop Out Window", action: #selector(showPopOut), keyEquivalent: "p")
        popOutItem.target = self
        menu.addItem(popOutItem)
        menu.addItem(contextAlertItem())
        if let actions = sessionActionsItem(sessions) {
            menu.addItem(actions)
        }
        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func refreshGlance() {
        guard let button = statusItem.button else { return }
        guard case .success(let (state, updated)) = loadState() else {
            button.image = nil
            button.title = "Mojo –"
            button.toolTip = "TokenMojo: no bridge data yet"
            return
        }
        let cost = String(format: "$%.2f", state.cost?.totalCostUsd ?? 0)
        var gauges: [GlanceGauge] = []
        // API-key users get no rate limits, so only the context gauge shows for them.
        if let limits = state.rateLimits {
            gauges = [limits.fiveHour, limits.sevenDay].enumerated().map { index, limit in
                let percent = livePercent(limit)
                return GlanceGauge(label: index == 0 ? "5h" : "7d", percent: percent, color: severity(percent ?? 0))
            }
        }
        gauges.append(GlanceGauge(label: "ctx", percent: state.contextWindow?.windowPercent,
                                  color: contextColor(state.contextWindow)))
        let summary = (gauges.map { "\($0.label) \(percentText($0.percent))" } + [cost]).joined(separator: " · ")
        button.title = ""
        button.image = glanceImage(gauges: gauges, trailing: cost)
        button.image?.accessibilityDescription = "Claude Code usage: " + summary
        button.toolTip = summary
        popOutView?.rootView = DashboardPanel(state: state, updated: updated, sessions: loadSessions())
    }

    @objc private func showPopOut() {
        if popOut == nil {
            let state: BridgeState, updated: Date
            switch loadState() {
            case .failure(let error):
                NSAlert(error: error).runModal()
                return
            case .success(let loaded):
                (state, updated) = loaded
            }
            let view = NSHostingView(rootView: DashboardPanel(state: state, updated: updated, sessions: loadSessions()))
            let panel = NSPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                                styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "TokenMojo"
            panel.contentView = view
            panel.level = .floating
            panel.isFloatingPanel = true
            // Accessory apps are never "active", so the default would hide the panel immediately.
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.center()
            panel.setFrameAutosaveName("TokenMojoPopOut")
            popOut = panel
            popOutView = view
        }
        popOut?.orderFrontRegardless()
    }

    private func loadState() -> Result<(BridgeState, Date), Error> {
        Result {
            let data = try Data(contentsOf: stateURL)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let state = try decoder.decode(BridgeState.self, from: data)
            let updated = try FileManager.default.attributesOfItem(atPath: stateURL.path)[.modificationDate] as? Date
            return (state, updated ?? Date())
        }
    }

    /// Open sessions, newest first. Claude Code signals no session end, so a terminal's newest file
    /// is its current session and stays listed while the terminal runs claude. A session with no
    /// terminal can only be judged by recent activity.
    private func loadSessions() -> [SessionSnapshot] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: sessionsURL,
                                                                includingPropertiesForKeys: [.contentModificationDateKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []  // Directory appears after the first bridge write.
        } catch {
            NSLog("TokenMojo: cannot list %@: %@", sessionsURL.path, error.localizedDescription)
            return []
        }
        let cutoff = Date().addingTimeInterval(-12 * 3600)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let saved: [(id: String, state: BridgeState, updated: Date)] = files.compactMap { file in
            guard file.pathExtension == "json",
                  let updated = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  // Writes are atomic renames, so an undecodable file is foreign and safe to skip.
                  let data = try? Data(contentsOf: file),
                  let state = try? decoder.decode(BridgeState.self, from: data) else { return nil }
            return (file.deletingPathExtension().lastPathComponent, state, updated)
        }
        var seenTerminals = Set<String>()
        return saved.sorted { $0.updated > $1.updated }
            .filter { session in
                guard let tty = session.state.cctokmonTty, !tty.isEmpty else { return session.updated > cutoff }
                return seenTerminals.insert(tty).inserted && (try? claudeIsRunning(on: tty)) == true
            }
            .map { SessionSnapshot(id: $0.id, state: $0.state, updated: $0.updated,
                                   memoryBytes: $0.state.cctokmonPid.flatMap(claudeMemory)) }
    }

    private func contextAlertItem() -> NSMenuItem {
        let current = ContextAlert.tokens
        let choices = NSMenu()
        for tokens in [0] + ContextAlert.presets {
            let choice = NSMenuItem(title: tokens == 0 ? "Off" : tokenText(tokens),
                                    action: #selector(setContextAlert(_:)), keyEquivalent: "")
            choice.target = self
            choice.tag = tokens
            choice.state = tokens == current ? .on : .off
            choices.addItem(choice)
        }
        let item = NSMenuItem(title: current == 0 ? "Context Alert" : "Context Alert: \(tokenText(current))",
                              action: nil, keyEquivalent: "")
        item.submenu = choices
        return item
    }

    @objc private func setContextAlert(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.tag, forKey: ContextAlert.defaultsKey)
        refreshGlance()
    }

    /// One entry per open terminal session; loadSessions already keeps one session per terminal.
    private func sessionActionsItem(_ sessions: [SessionSnapshot]) -> NSMenuItem? {
        let reachable = sessions.filter { !($0.state.cctokmonTty ?? "").isEmpty }
        guard !reachable.isEmpty else { return nil }
        let sessionsMenu = NSMenu()
        for session in reachable {
            let state = session.state
            let actions = NSMenu()
            for (title, command) in [("Compact", "/compact"), ("Clear…", "/clear")] {
                let action = NSMenuItem(title: title, action: #selector(sendToSession(_:)), keyEquivalent: "")
                action.target = self
                action.representedObject = SessionCommand(tty: state.cctokmonTty ?? "", herdr: state.cctokmonHerdr, command: command,
                                                          title: state.displayTitle)
                actions.addItem(action)
            }
            let entry = NSMenuItem(title: "\(state.displayTitle) · ctx \(percentText(state.contextWindow?.windowPercent))",
                                   action: nil, keyEquivalent: "")
            entry.submenu = actions
            sessionsMenu.addItem(entry)
        }
        let item = NSMenuItem(title: "Session Actions", action: nil, keyEquivalent: "")
        item.submenu = sessionsMenu
        return item
    }

    @objc private func sendToSession(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? SessionCommand else { return }
        NSApp.activate(ignoringOtherApps: true)
        if target.command == "/clear" {
            let confirm = NSAlert()
            confirm.messageText = "Clear \(target.title)?"
            confirm.informativeText = "Claude Code starts a new conversation in that terminal. The current one leaves its context."
            confirm.addButton(withTitle: "Clear")
            confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
        }
        do {
            if let herdr = target.herdr {
                try promptHerdrPane(herdr, text: target.command)
            } else {
                try typeIntoITerm(tty: target.tty, text: target.command)
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

struct DashboardPanel: View {
    let state: BridgeState
    let updated: Date
    let sessions: [SessionSnapshot]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let limits = state.rateLimits {
                HStack(spacing: 10) {
                    LimitRing(title: "5-hour limit", limit: limits.fiveHour)
                    LimitRing(title: "7-day limit", limit: limits.sevenDay)
                }
            }
            if let context = state.contextWindow {
                ContextCard(context: context)
            }
            statTiles
            if !sessions.isEmpty {
                sessionList
            }
            Label("Updated \(RelativeDateTimeFormatter().localizedString(for: updated, relativeTo: Date()))",
                  systemImage: "clock")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(LinearGradient(colors: [.orange, .pink], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text(state.model?.displayName ?? "Claude Code").font(.headline)
                if let name = state.sessionName {
                    Text(name).font(.subheadline).lineLimit(1)
                }
                if let dir = state.workspace?.currentDir {
                    Label(dir.replacingOccurrences(of: NSHomeDirectory(), with: "~"), systemImage: "folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    private var sessionList: some View {
        let totalCost = sessions.reduce(0) { $0 + ($1.state.cost?.totalCostUsd ?? 0) }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("Open sessions", systemImage: "rectangle.stack")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(sessions.count) · \(String(format: "$%.2f", totalCost)) total")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.bottom, 4)
            ForEach(sessions) { session in
                SessionRow(session: session, isCurrent: session.id == state.sessionId)
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private var statTiles: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            StatTile(icon: "dollarsign.circle.fill", tint: .green, label: "Session cost",
                     value: String(format: "$%.4f", state.cost?.totalCostUsd ?? 0))
            StatTile(icon: "plus.forwardslash.minus", tint: .orange, label: "Lines changed",
                     value: "+\((state.cost?.totalLinesAdded ?? 0).formatted()) / −\((state.cost?.totalLinesRemoved ?? 0).formatted())")
            StatTile(icon: "arrow.down.circle.fill", tint: .blue, label: "Input tokens",
                     value: (state.contextWindow?.totalInputTokens ?? 0).formatted())
            StatTile(icon: "arrow.up.circle.fill", tint: .purple, label: "Output tokens",
                     value: (state.contextWindow?.totalOutputTokens ?? 0).formatted())
        }
    }
}

struct LimitRing: View {
    let title: String
    let limit: BridgeState.Limit?

    var body: some View {
        let percent = livePercent(limit)
        let color = Color(nsColor: severity(percent ?? 0))
        VStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.1), lineWidth: 9)
                Circle()
                    .trim(from: 0, to: min(percent ?? 0, 100) / 100)
                    .stroke(LinearGradient(colors: [color.opacity(0.7), color], startPoint: .top, endPoint: .bottom),
                            style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text(percentText(percent))
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(width: 76, height: 76)
            Text(title).font(.subheadline.weight(.semibold))
            Text(resetText(limit)).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ContextCard: View {
    let context: BridgeState.ContextWindow

    var body: some View {
        let percent = context.windowPercent ?? 0
        let size = context.contextWindowSize.map(tokenText) ?? "?"
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Context window", systemImage: "brain.head.profile")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(percentText(percent)) of \(size)").font(.subheadline).monospacedDigit()
            }
            CapsuleBar(percent: percent, color: contextColor(context)).frame(height: 8)
        }
        .padding(12)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct SessionRow: View {
    let session: SessionSnapshot
    let isCurrent: Bool

    var body: some View {
        let state = session.state
        let folder = state.workspace?.currentDir.map { URL(fileURLWithPath: $0).lastPathComponent }
        let isActive = session.updated.timeIntervalSinceNow > -600
        let context = state.contextWindow?.windowPercent ?? 0
        let ageFormatter = RelativeDateTimeFormatter()
        ageFormatter.unitsStyle = .abbreviated
        return HStack(spacing: 10) {
            Circle()
                .fill(isActive ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
                .help(isActive ? "Active in the last 10 minutes" : "Idle")
            VStack(alignment: .leading, spacing: 2) {
                Text(folder ?? state.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text([folder == nil ? nil : state.sessionName, state.model?.displayName,
                      session.memoryBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory) },
                      ageFormatter.localizedString(for: session.updated, relativeTo: Date())]
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                Text(String(format: "$%.2f", state.cost?.totalCostUsd ?? 0))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                HStack(spacing: 4) {
                    CapsuleBar(percent: context, color: contextColor(state.contextWindow)).frame(width: 36, height: 5)
                    Text(percentText(context)).font(.caption2).monospacedDigit()
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(isCurrent ? Color.accentColor.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct CapsuleBar: View {
    let percent: Double
    let color: NSColor

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                Capsule()
                    .fill(LinearGradient(colors: [.teal, Color(nsColor: color)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: geometry.size.width * min(percent, 100) / 100)
            }
        }
    }
}

struct StatTile: View {
    let icon: String
    let tint: Color
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(value).font(.system(.body, design: .rounded).weight(.semibold)).monospacedDigit()
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}

/// One-row menu bar glance: label, ring gauge and percentage per limit, then a trailing note.
func glanceImage(gauges: [GlanceGauge], trailing: String) -> NSImage {
    let labelFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    let ring: CGFloat = 15, lineWidth: CGFloat = 2.5, gap: CGFloat = 4, groupGap: CGFloat = 8
    let groupWidths = gauges.map {
        textWidth($0.label, labelFont) + gap + ring + gap + textWidth(percentText($0.percent), valueFont) + groupGap
    }
    let height = NSStatusBar.system.thickness
    let size = NSSize(width: groupWidths.reduce(0, +) + textWidth(trailing, valueFont), height: height)

    // Colors resolve at draw time, so the glance follows light/dark menu bars.
    return NSImage(size: size, flipped: false) { _ in
        let midY = height / 2
        var x: CGFloat = 0
        for gauge in gauges {
            drawText(gauge.label, font: labelFont, color: .labelColor, x: x, midY: midY)
            x += textWidth(gauge.label, labelFont) + gap
            let center = NSPoint(x: x + ring / 2, y: midY)
            let radius = (ring - lineWidth) / 2
            let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                                    width: radius * 2, height: radius * 2))
            track.lineWidth = lineWidth
            NSColor.tertiaryLabelColor.setStroke()
            track.stroke()
            if let pct = gauge.percent, pct > 0 {
                let arc = NSBezierPath()
                arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                              endAngle: 90 - 360 * min(pct, 100) / 100, clockwise: true)
                arc.lineWidth = lineWidth
                arc.lineCapStyle = .round
                gauge.color.setStroke()
                arc.stroke()
            }
            x += ring + gap
            let value = percentText(gauge.percent)
            drawText(value, font: valueFont, color: .labelColor, x: x, midY: midY)
            x += textWidth(value, valueFont) + groupGap
        }
        drawText(trailing, font: valueFont, color: .labelColor, x: x, midY: midY)
        return true
    }
}

// nil once the window has reset: the bridge only refreshes on the next Claude Code interaction.
func livePercent(_ limit: BridgeState.Limit?) -> Double? {
    guard let pct = limit?.usedPercentage else { return nil }
    if let resetsAt = limit?.resetsAt, Date(timeIntervalSince1970: resetsAt) < Date() { return nil }
    return pct
}

func resetText(_ limit: BridgeState.Limit?) -> String {
    guard let resetsAt = limit?.resetsAt else { return limit?.usedPercentage == nil ? "n/a" : " " }
    let reset = Date(timeIntervalSince1970: resetsAt)
    if reset < Date() { return "Reset — awaiting update" }
    let when = reset.timeIntervalSinceNow > 86_400
        ? reset.formatted(.dateTime.weekday().hour().minute())
        : reset.formatted(date: .omitted, time: .shortened)
    return "Resets \(when)"
}

/// Red once the context holds the alert's token count; otherwise coloured by share of the real window.
func contextColor(_ context: BridgeState.ContextWindow?) -> NSColor {
    if ContextAlert.tokens > 0, let used = context?.usedTokens, used >= ContextAlert.tokens { return .systemRed }
    return severity(context?.windowPercent ?? 0)
}

/// Types text and Return into the iTerm2 session on the terminal, as if at the keyboard.
func typeIntoITerm(tty: String, text: String) throws {
    // The name comes from a file on disk and is spliced into AppleScript, so accept only the ps form.
    guard tty.range(of: #"^ttys[0-9]+$"#, options: .regularExpression) != nil else {
        throw SessionCommandError(errorDescription: "Unexpected terminal name: \(tty)")
    }
    guard try claudeIsRunning(on: tty) else {
        throw SessionCommandError(errorDescription: "Claude Code is no longer running in /dev/\(tty).")
    }
    let source = """
    tell application "iTerm2"
        repeat with w in windows
            repeat with t in tabs of w
                repeat with s in sessions of t
                    if tty of s is "/dev/\(tty)" then
                        tell s to write text "\(text)" newline no
                        tell s to write text (character id 13) newline no
                        return true
                    end if
                end repeat
            end repeat
        end repeat
    end tell
    return false
    """
    var scriptError: NSDictionary?
    let reply = NSAppleScript(source: source)?.executeAndReturnError(&scriptError)
    if let scriptError {
        let message = scriptError[NSAppleScript.errorMessage] as? String ?? "AppleScript failed"
        throw SessionCommandError(errorDescription: "Cannot type into iTerm2: \(message)")
    }
    guard reply?.booleanValue == true else {
        throw SessionCommandError(errorDescription: "No iTerm2 session uses /dev/\(tty). Only iTerm2 is supported.")
    }
}

/// Submits text to the Claude Code agent in a herdr pane; herdr refuses if the pane has no agent.
func promptHerdrPane(_ herdr: BridgeState.HerdrPane, text: String) throws {
    // The values come from a file on disk, so run only a herdr binary and pass a plain pane id.
    guard herdr.bin.hasPrefix("/"), URL(fileURLWithPath: herdr.bin).lastPathComponent == "herdr",
          herdr.pane.range(of: #"^[A-Za-z0-9][A-Za-z0-9:_-]*$"#, options: .regularExpression) != nil else {
        throw SessionCommandError(errorDescription: "Unexpected herdr pane: \(herdr.pane)")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: herdr.bin)
    process.arguments = ["agent", "prompt", herdr.pane, text]
    process.environment = ProcessInfo.processInfo.environment.merging(["HERDR_SOCKET_PATH": herdr.socket]) { $1 }
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let reply = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw SessionCommandError(errorDescription: "herdr could not send \(text) to pane \(herdr.pane): \(reply)")
    }
}

private func claudeIsRunning(on tty: String) throws -> Bool {
    try runsClaude(processSelection: ["-t", tty])
}

/// Whether ps lists a claude command among the processes it selects. The kernel's own process
/// name is the binary's version (such as 2.1.339), so ask ps, which names it from argv[0].
private func runsClaude(processSelection: [String]) throws -> Bool {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = processSelection + ["-o", "comm="]
    let output = Pipe()
    ps.standardOutput = output
    try ps.run()
    let commands = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    ps.waitUntilExit()
    return commands.split(separator: "\n").contains {
        URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespaces)).lastPathComponent == "claude"
    }
}

/// Memory the session's Claude process uses, as Activity Monitor's Memory column counts it.
/// Nil once the process has exited or its pid now belongs to another program.
func claudeMemory(pid: Int32) -> UInt64? {
    guard (try? runsClaude(processSelection: ["-p", String(pid)])) == true else { return nil }
    var usage = rusage_info_v2()
    let status = withUnsafeMutablePointer(to: &usage) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
    }
    return status == 0 ? usage.ri_phys_footprint : nil
}

func tokenText(_ tokens: Int) -> String {
    tokens >= 1_000_000 ? "\(tokens / 1_000_000)M" : "\(tokens / 1000)k"
}

func severity(_ pct: Double) -> NSColor {
    pct >= 80 ? .systemRed : pct >= 50 ? .systemOrange : .systemGreen
}

func percentText(_ pct: Double?) -> String {
    pct.map { "\(Int($0))%" } ?? "–"
}

private func textWidth(_ text: String, _ font: NSFont) -> CGFloat {
    ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
}

private func drawText(_ text: String, font: NSFont, color: NSColor, x: CGFloat, midY: CGFloat) {
    let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    string.draw(at: NSPoint(x: x, y: midY - string.size().height / 2))
}

let app = NSApplication.shared
let controller = MenuBarController()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
