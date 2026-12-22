import SwiftUI

/// The top of the panel: what to do right now. Shown only when there is a nudge.
struct NowSection: View {
    let nudge: Nudge
    let onBreathe: () -> Void
    let onExercise: (Exercise) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: nudge.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(.orange.opacity(0.15)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(nudge.title).font(.system(size: 12, weight: .medium))
                    Text(nudge.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if nudge.kind == .breathe { ChipButton(label: "1 min", action: onBreathe) }
                DismissButton(action: onDismiss)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            if nudge.kind == .move { exerciseButtons }
        }
        .padding(.vertical, 4)
    }

    private var exerciseButtons: some View {
        HStack(spacing: 4) {
            ForEach(Exercise.allCases) { exercise in
                ChipButton(label: exercise.name) { onExercise(exercise) }
            }
        }
        .padding(.leading, 44)
        .padding(.bottom, 4)
    }
}

/// Says that Oura's Rest Mode is on, which is why there is no activity score.
struct RestModeBar: View {
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "moon.zzz.fill")
                .font(.system(size: 12))
                .foregroundStyle(.indigo)
            Text("Rest mode is on. Take it easy.")
                .font(.system(size: 12, weight: .medium))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.indigo.opacity(0.22)))
        .padding(.top, 5)
        .padding(.bottom, 7)
        .accessibilityElement(children: .combine)
    }
}

struct ChipButton: View {
    let label: String
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .padding(.horizontal, 8)
                .frame(height: 22)
                .foregroundStyle(isHovered ? Color.white : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.08)))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .onHover { isHovered = $0 }
    }
}

/// Hides the nudge for an hour.
private struct DismissButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(isHovered ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .focusEffectDisabled()
        .help("Hide for an hour")
        .accessibilityLabel("Hide for an hour")
    }
}
