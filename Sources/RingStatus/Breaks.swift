import SwiftUI

struct BreakView: View {
    let activeBreak: Break
    let onFinishEarly: () -> Void
    let onEnd: () -> Void

    var body: some View {
        switch activeBreak.activity {
        case .breathing:
            BreathingView(activeBreak: activeBreak, onEnd: onEnd)
        case .exercise(let exercise):
            ExerciseView(exercise: exercise, activeBreak: activeBreak, onFinishEarly: onFinishEarly, onEnd: onEnd)
        }
    }
}

/// Crossfades a running break into its finish screen. The running screen stays laid out underneath,
/// so the panel keeps its height and doesn't jump.
private struct BreakScreen<Symbol: View, Details: View>: View {
    let tint: Color
    let isDone: Bool
    let finish: Break.Activity
    let onEnd: () -> Void
    @ViewBuilder let symbol: Symbol
    @ViewBuilder let details: Details

    var body: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.12))
                        .frame(width: 130, height: 130)
                    symbol
                }
                .frame(height: 140)
                details
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .opacity(isDone ? 0 : 1)
            .allowsHitTesting(!isDone)
            .accessibilityHidden(isDone)
            if isDone {
                DoneView(activity: finish, onClose: onEnd)
                    .transition(.opacity)
            }
        }
        .animation(.strongEaseOut(0.3), value: isDone)
    }
}

private func remaining(of activeBreak: Break, at date: Date) -> Double? {
    activeBreak.seconds.map { max(0, Double($0) - date.timeIntervalSince(activeBreak.startedAt)) }
}

/// Paced breathing with a circle that grows on the inhale and shrinks on the longer exhale.
private struct BreathingView: View {
    let activeBreak: Break
    let onEnd: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let inhale = 4.0, exhale = 6.0

    var body: some View {
        TimelineView(.animation) { context in
            let elapsed = context.date.timeIntervalSince(activeBreak.startedAt)
            let remaining = remaining(of: activeBreak, at: context.date) ?? 0
            let cycle = elapsed.truncatingRemainder(dividingBy: Self.inhale + Self.exhale)
            let isInhaling = cycle < Self.inhale
            let progress = isInhaling ? cycle / Self.inhale : 1 - (cycle - Self.inhale) / Self.exhale
            let eased = 0.5 - cos(progress * .pi) / 2

            BreakScreen(tint: .teal, isDone: remaining == 0, finish: activeBreak.activity, onEnd: onEnd) {
                Circle()
                    .fill(Color.teal.opacity(0.35))
                    .frame(width: 130, height: 130)
                    .scaleEffect(reduceMotion ? 0.7 : 0.45 + 0.55 * eased)
                Text(isInhaling ? "Breathe in" : "Breathe out")
                    .font(.system(size: 13, weight: .medium))
            } details: {
                Text(Format.countdown(remaining))
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(.secondary)
                ChipButton(label: "Stop", action: onEnd)
            }
        }
    }
}

private struct ExerciseView: View {
    let exercise: Exercise
    let activeBreak: Break
    let onFinishEarly: () -> Void
    let onEnd: () -> Void

    var body: some View {
        TimelineView(.periodic(from: activeBreak.startedAt, by: 0.25)) { context in
            let remaining = remaining(of: activeBreak, at: context.date)

            BreakScreen(tint: .orange, isDone: activeBreak.isFinishedEarly || remaining == 0, finish: activeBreak.activity, onEnd: onEnd) {
                if let remaining, let total = activeBreak.seconds {
                    Circle()
                        .trim(from: 0, to: remaining / Double(total))
                        .stroke(Color.orange, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .frame(width: 124, height: 124)
                }
                ExerciseFigure(exercise: exercise)
                    .foregroundStyle(.orange)
                    .frame(width: 56, height: 56)
            } details: {
                VStack(spacing: 2) {
                    Text(exercise.goal)
                        .font(.system(size: 13, weight: .medium))
                    if let remaining {
                        Text(Format.countdown(remaining))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 4) {
                    ChipButton(label: "Done", action: onFinishEarly)
                    ChipButton(label: "Skip", action: onEnd)
                }
            }
        }
    }
}

/// The finish screen after a breathing break or an exercise; closes itself after a while.
private struct DoneView: View {
    let activity: Break.Activity
    let onClose: () -> Void
    @State private var line: String
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How long the symbol takes to land; the text and button follow it.
    static let symbolDuration = 1.2

    init(activity: Break.Activity, onClose: @escaping () -> Void) {
        self.activity = activity
        self.onClose = onClose
        let lines = switch activity {
        case .breathing: ["Feeling better, right?", "Good reset.", "That was a good minute.", "Calmer already.", "Easier now?"]
        case .exercise: ["Blood’s moving again.", "Feeling better, right?", "That counts. Nice.", "Wide awake now.", "Good one."]
        }
        _line = State(initialValue: lines.randomElement()!)
    }

    var body: some View {
        VStack(spacing: 14) {
            Group {
                switch activity {
                case .breathing: RippleSymbol()
                case .exercise: ClosingRing()
                }
            }
            .frame(height: 112)
            Text(line)
                .font(.system(size: 13, weight: .medium))
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 4)
                .animation(.strongEaseOut(0.5).delay(reduceMotion ? 0.1 : Self.symbolDuration + 0.4), value: appeared)
            ChipButton(label: "Continue", action: onClose)
                .opacity(appeared ? 1 : 0)
                .animation(.strongEaseOut(0.5).delay(reduceMotion ? 0.3 : Self.symbolDuration + 1.2), value: appeared)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 14)
        .onAppear { appeared = true }
        .task {
            guard (try? await Task.sleep(for: .seconds(30))) != nil else { return }
            onClose()
        }
    }
}

/// A drop settling into still water; the ripples keep spreading slowly while the screen is open.
private struct RippleSymbol: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false
    @State private var spreading = false

    private static let fallDuration = DoneView.symbolDuration
    private static let rippleIn = Animation.strongEaseOut(0.7)
    /// Speeds up like a falling drop, then stops on the surface.
    private static let fall = Animation.timingCurve(0.5, 0, 0.9, 0.6, duration: fallDuration)

    var body: some View {
        ZStack {
            ripple(width: 56, height: 16)
                .scaleEffect(spreading ? 1.25 : 0.6)
                .opacity(spreading ? 0 : 0.5)
            ripple(width: 56, height: 16)
                .scaleEffect(settled ? 1 : 0.5)
                .opacity(settled ? 1 : 0)
                .animation(reduceMotion ? .easeOut(duration: 0.2) : Self.rippleIn.delay(Self.fallDuration + 0.08), value: settled)
            ripple(width: 32, height: 9)
                .scaleEffect(settled ? 1 : 0.5)
                .opacity(settled ? 1 : 0)
                .animation(reduceMotion ? .easeOut(duration: 0.2) : Self.rippleIn.delay(Self.fallDuration), value: settled)
            Drop()
                .fill(Color.calmViolet)
                .frame(width: 24, height: 34)
                .offset(y: -12 + (settled || reduceMotion ? 0 : -44))
                .animation(reduceMotion ? nil : Self.fall, value: settled)
                .opacity(settled ? 1 : 0)
                .animation(.easeOut(duration: 0.3), value: settled)
        }
        .frame(width: 80, height: 64)
        .offset(y: 8)
        .onAppear {
            settled = true
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 3.2).delay(Self.fallDuration + 0.8).repeatForever(autoreverses: false)) { spreading = true }
        }
    }

    private func ripple(width: CGFloat, height: CGFloat) -> some View {
        Ellipse()
            .stroke(Color.calmTeal, lineWidth: 2.5)
            .frame(width: width, height: height)
    }
}

private struct Drop: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = rect.width / 2
        let center = CGPoint(x: rect.midX, y: rect.maxY - radius)
        let tip = CGPoint(x: rect.midX, y: rect.minY)
        var path = Path()
        path.move(to: tip)
        path.addCurve(to: CGPoint(x: rect.maxX, y: center.y),
                      control1: CGPoint(x: rect.midX + radius * 0.25, y: rect.minY + rect.height * 0.2),
                      control2: CGPoint(x: rect.maxX, y: center.y - radius * 0.9))
        path.addArc(center: center, radius: radius, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
        path.addCurve(to: tip,
                      control1: CGPoint(x: rect.minX, y: center.y - radius * 0.9),
                      control2: CGPoint(x: rect.midX - radius * 0.25, y: rect.minY + rect.height * 0.2))
        path.closeSubpath()
        return path
    }
}

/// An orange ring that closes, then a check: the exercise is done.
private struct ClosingRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var closed = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.orange.opacity(0.15), lineWidth: 7)
            Circle()
                .trim(from: 0, to: closed ? 1 : 0)
                .stroke(Color.orange, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(reduceMotion ? nil : .timingCurve(0.65, 0, 0.35, 1, duration: DoneView.symbolDuration), value: closed)
            Image(systemName: "checkmark")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(.orange)
                .scaleEffect(closed || reduceMotion ? 1 : 0.6)
                .opacity(closed ? 1 : 0)
                .animation(reduceMotion ? .easeOut(duration: 0.2)
                           : .spring(duration: 0.4, bounce: 0.3).delay(DoneView.symbolDuration), value: closed)
        }
        .frame(width: 62, height: 62)
        .onAppear { closed = true }
    }
}
