import SwiftUI

private enum Metric: CaseIterable, Identifiable {
    case readiness, sleep, activity
    var id: Self { self }

    var title: String {
        switch self {
        case .readiness: "Readiness"
        case .sleep: "Sleep"
        case .activity: "Activity"
        }
    }

    var color: Color {
        switch self {
        case .readiness: .teal
        case .sleep: .indigo
        case .activity: .orange
        }
    }

    func score(_ day: DayScores) -> Int? {
        switch self {
        case .readiness: day.readiness
        case .sleep: day.sleep
        case .activity: day.activity
        }
    }
}

struct MenuPanel: View {
    let store: OuraStore
    @Environment(\.openURL) private var openURL
    @State private var panelHeight: CGFloat = 0
    @AppStorage(NudgeNotifier.enabledKey) private var nudgeNotifications = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            MenuDivider()
            content
        }
        .padding(6)
        .frame(width: 300)
        .background(MenuMaterial())
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        .background(RoundedPanelWindow(height: panelHeight))
        .onAppear { Task { await store.refresh() } }
    }

    @ViewBuilder private var content: some View {
        if let activeBreak = store.activeBreak {
            BreakView(activeBreak: activeBreak, onFinishEarly: store.finishBreakEarly, onEnd: store.endBreak)
                .id(activeBreak.startedAt)
        } else {
            phaseContent
        }
    }

    @ViewBuilder private var phaseContent: some View {
        switch store.phase {
        case .loaded:
            if let snapshot = store.snapshot { loaded(snapshot) }
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, minHeight: 150)
        case .signedOut:
            EmptyState(text: store.signInError ?? "Your readiness, sleep and activity scores will show up here.")
            MenuDivider()
            MenuItem(title: store.isSigningIn ? "Signing In…" : "Sign In with Oura…") { store.signIn() }
            MenuItem.quit
        case .missingClient:
            EmptyState(text: "Add your Oura app’s client ID and token URL to oura.env, then run build.sh again.")
            MenuDivider()
            MenuItem(title: "Open Oura Developer Apps") { openURL(URL(string: "https://developer.ouraring.com/applications")!) }
            MenuItem.quit
        case .failed(let message):
            EmptyState(text: message)
            MenuDivider()
            MenuItem(title: "Try Again") { Task { await store.refresh(force: true) } }
        }
    }

    private func loaded(_ snapshot: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let nudge = snapshot.nudges.first {
                NowSection(nudge: nudge, onBreathe: store.startBreathing, onExercise: store.startExercise,
                           onDismiss: { store.snooze(nudge.kind) })
                MenuDivider()
            }
            if Metric.allCases.allSatisfy({ $0.score(snapshot.today) == nil }) {
                VStack(spacing: 12) {
                    NightSymbol()
                    Text("Today’s scores show up after your ring syncs with the Oura app.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
                .padding(.bottom, 16)
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Metric.allCases) { ScoreColumn(metric: $0, days: snapshot.days) }
                }
                .padding(.horizontal, 4)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }

            if snapshot.sleepDuration != nil || snapshot.restingHeartRate != nil {
                MenuDivider()
                StatSection(title: "Last night") {
                    StatRow(symbol: "moon.zzz", title: "Sleep", value: snapshot.sleepDuration.map { Format.duration(minutes: Int($0 / 60)) } ?? "—")
                    StatRow(symbol: "heart", title: "Resting heart rate", value: snapshot.restingHeartRate.map { "\($0) bpm" } ?? "—")
                }
            }
            if snapshot.steps != nil || snapshot.moveGoal != nil || snapshot.stress != nil {
                MenuDivider()
                StatSection(title: "Today") {
                    StatRow(symbol: "shoeprints.fill", title: "Steps",
                            value: snapshot.steps.map { $0.formatted(.number.locale(Format.locale)) } ?? "—")
                    StatRow(symbol: "flame", title: "Move goal", value: snapshot.moveGoal.map { "\(Int(($0 * 100).rounded()))%" } ?? "—")
                    StatRow(symbol: "waveform.path.ecg", title: "Your day", value: snapshot.stress.map(stressText) ?? "—")
                }
            }
            Color.clear.frame(height: 6)
        }
    }

    /// Shown only when the scores may be out of date; fresh data needs no caption.
    private var staleText: String? {
        guard store.phase == .loaded, let updatedAt = store.updatedAt, Date().timeIntervalSince(updatedAt) > 3600 else { return nil }
        return "Updated " + updatedAt.formatted(.relative(presentation: .named).locale(Format.locale))
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 38, height: 38)
                .padding(-4)
            VStack(alignment: .leading, spacing: 2) {
                Text("Ring Status")
                    .font(.system(size: 13, weight: .semibold))
                if let snapshot = store.snapshot {
                    HStack(spacing: 5) {
                        Circle().fill(.green).frame(width: 6, height: 6)
                        Text("Oura").font(.system(size: 11)).foregroundStyle(.secondary)
                        if let battery = snapshot.battery { RingBattery(battery: battery) }
                    }
                }
                if let staleText {
                    Text(staleText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if store.phase != .signedOut && store.phase != .missingClient {
                gearMenu
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private var gearMenu: some View {
        Menu {
            Button("Breathe for 1 Minute", action: store.startBreathing)
                .keyboardShortcut("b")
            Menu("Exercise") {
                ForEach(Exercise.allCases) { exercise in
                    Button(exercise.goal) { store.startExercise(exercise) }
                }
            }
            Divider()
            Toggle("Nudge Notifications", isOn: $nudgeNotifications)
            Toggle("Open at Login", isOn: Binding(get: { LoginItem.shared.isEnabled }, set: { LoginItem.shared.set($0) }))
            Divider()
            Button("Sign Out") { store.signOut() }
            Divider()
            if Updates.controller != nil {
                Button("Check for Updates…", action: Updates.checkNow)
            }
            Button("Website") { openURL(URL(string: "https://ringstatus.app/?ref=app")!) }
            Button("Quit Ring Status") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.trailing, 4)
        .focusable(false)
        .help("Settings")
    }
}

/// One score: a ring with today's value, its name, and the week as a sparkline.
/// Hovering the sparkline shows that day's value in the ring.
private struct ScoreColumn: View {
    let metric: Metric
    let days: [DayScores]
    @State private var hoveredIndex: Int?
    private static let sparklineWidth: CGFloat = 64

    private var shownIndex: Int { hoveredIndex ?? days.count - 1 }
    private var shownScore: Int? { metric.score(days[shownIndex]) }

    private var caption: String {
        guard let hoveredIndex, hoveredIndex != days.count - 1 else { return metric.title }
        return days[hoveredIndex].day.formatted(.dateTime.weekday(.wide).locale(Format.locale))
    }

    var body: some View {
        VStack(spacing: 6) {
            ScoreRing(score: shownScore, color: metric.color)
                .frame(width: 58, height: 58)
            Text(caption)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hoveredIndex == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.12), value: caption)
            Sparkline(values: days.map(metric.score), color: metric.color, highlighted: shownIndex)
                .frame(width: Self.sparklineWidth, height: 18)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        hoveredIndex = min(days.count - 1, max(0, Int((point.x / Self.sparklineWidth * CGFloat(days.count)).rounded(.down))))
                    case .ended:
                        hoveredIndex = nil
                    }
                }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ScoreRing: View {
    let score: Int?
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.08), lineWidth: 5)
            Circle()
                .trim(from: 0, to: Double(score ?? 0) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(score.map(String.init) ?? "—")
                .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(score == nil ? .secondary : .primary)
                .contentTransition(.numericText())
        }
        .padding(2.5)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: score)
    }
}

/// Seven days as a line; missing days break it. The highlighted day gets a dot.
private struct Sparkline: View {
    let values: [Int?]
    let color: Color
    let highlighted: Int

    var body: some View {
        Canvas { context, size in
            let known = values.compactMap { $0 }
            guard !known.isEmpty else { return }
            let low = Double(known.min()! - 4), high = Double(known.max()! + 4)
            let step = size.width / CGFloat(max(1, values.count - 1))
            func point(_ index: Int, _ value: Int) -> CGPoint {
                let y = (Double(value) - low) / (high - low)
                return CGPoint(x: CGFloat(index) * step, y: 2 + (size.height - 4) * (1 - y))
            }
            var path = Path()
            var isDrawing = false
            for (index, value) in values.enumerated() {
                guard let value else { isDrawing = false; continue }
                if isDrawing { path.addLine(to: point(index, value)) } else { path.move(to: point(index, value)) }
                isDrawing = true
            }
            context.stroke(path, with: .color(color.opacity(0.55)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            if let value = values[highlighted] {
                let center = point(highlighted, value)
                context.fill(Path(ellipseIn: CGRect(x: center.x - 2.5, y: center.y - 2.5, width: 5, height: 5)), with: .color(color))
            }
        }
    }
}

/// A crescent moon with a few slowly twinkling stars, while the ring hasn't synced today.
private struct NightSymbol: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var twinkle = false

    private static let stars: [(x: CGFloat, y: CGFloat, size: CGFloat, delay: Double)] =
        [(-38, -20, 6, 0), (34, -26, 4, 0.8), (40, 10, 5, 1.6)]

    var body: some View {
        ZStack {
            Crescent()
                .fill(Metric.sleep.color, style: FillStyle(eoFill: true))
                .clipShape(Circle())
                .frame(width: 46, height: 46)
            ForEach(Self.stars.indices, id: \.self) { index in
                let star = Self.stars[index]
                Image(systemName: "sparkle")
                    .font(.system(size: star.size * 1.6))
                    .foregroundStyle(Color.calmTeal)
                    .offset(x: star.x, y: star.y)
                    .opacity(reduceMotion ? 0.8 : (twinkle ? 0.9 : 0.25))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 2.4).repeatForever().delay(star.delay), value: twinkle)
            }
        }
        .frame(width: 100, height: 64)
        .accessibilityHidden(true)
        .onAppear { twinkle = true }
    }
}

/// A full circle and a shifted one; filled even-odd and clipped to the first, they leave a crescent.
private struct Crescent: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(ellipseIn: rect)
        path.addEllipse(in: rect.insetBy(dx: rect.width * 0.06, dy: rect.width * 0.06).offsetBy(dx: rect.width * 0.32, dy: -rect.width * 0.22))
        return path
    }
}

private struct StatSection<Rows: View>: View {
    let title: String
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 4)
            rows
        }
    }
}

private struct StatRow: View {
    let symbol: String
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(title).font(.system(size: 12))
            Spacer()
            Text(value)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }
}

/// The ring's charge under the title; orange when it needs charging, as in the menu bar.
private struct RingBattery: View {
    let battery: Battery

    private var symbol: String {
        if battery.isCharging { return "battery.100percent.bolt" }
        if battery.isLow { return "battery.25percent" }
        switch battery.level {
        case ..<51: return "battery.50percent"
        case ..<86: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 11))
            Text("\(battery.level)%").font(.system(size: 11).monospacedDigit())
        }
        .foregroundStyle(battery.isLow ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
        .help(battery.isLow ? "Charge your ring" : "Ring battery")
    }
}

/// Signed-out, error and setup states: faded dashed rings and one line.
private struct EmptyState: View {
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                ForEach(Metric.allCases) { metric in
                    Circle()
                        .stroke(metric.color.opacity(0.45), style: StrokeStyle(lineWidth: 2.5, dash: [3, 3.5]))
                        .frame(width: 26, height: 26)
                }
            }
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
    }
}

private struct MenuDivider: View {
    var body: some View {
        Rectangle()
            .fill(.primary.opacity(0.08))
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
    }
}

/// A full-width row that highlights like a native menu item.
private struct MenuItem: View {
    let title: String
    let action: () -> Void
    @State private var isHovered = false

    static var quit: some View {
        MenuItem(title: "Quit Ring Status") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(isHovered ? Color.white : Color.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? Color.accentColor : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovered = $0 }
    }
}

/// Rounds the MenuBarExtra window to the system menu radius; on macOS 26 it otherwise
/// keeps near-square corners under a rounded shadow.
private struct RoundedPanelWindow: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> NSView { WindowHook() }
    func updateNSView(_ nsView: NSView, context: Context) {
        let height = height
        DispatchQueue.main.async { (nsView as? WindowHook)?.fit(height: height) }
    }

    private final class WindowHook: NSView {
        /// MenuBarExtra grows its window with the content but never shrinks it (e.g. after sign-out).
        func fit(height: CGFloat) {
            guard let window, height > 0, abs(height - window.frame.height) > 0.5 else { return }
            var frame = window.frame
            frame.origin.y = frame.maxY - height
            frame.size.height = height
            window.setFrame(frame, display: true)
            window.invalidateShadow()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let frameView = window.contentView?.superview else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            frameView.wantsLayer = true
            frameView.layer?.cornerRadius = 12
            frameView.layer?.cornerCurve = .continuous
            frameView.layer?.masksToBounds = true
            window.invalidateShadow()
        }
    }
}

/// Matches the opaque menu bar menus of macOS 26 (Battery, Weather) in light and dark mode.
private struct MenuMaterial: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle().fill(colorScheme == .dark ? Color(white: 0.06) : Color(white: 0.96))
    }
}

/// Oura's verdict when the day has one, otherwise time spent in high stress so far.
private func stressText(_ stress: Stress) -> String {
    if let summary = stress.summary { return summary.capitalized }
    let minutes = stress.highSeconds / 60
    return minutes == 0 ? "No stress yet" : "\(Format.duration(minutes: minutes)) stress"
}
