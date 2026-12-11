import SwiftUI

/// A short exercise snack offered with the move nudge.
enum Exercise: String, CaseIterable, Identifiable {
    case squats, pushUps, plank

    var id: String { rawValue }

    var name: String {
        switch self {
        case .squats: "Squats"
        case .pushUps: "Push-ups"
        case .plank: "Plank"
        }
    }

    /// Side-view stick figure on a 24 × 24 grid, facing right: head centre, then limbs as polylines.
    /// SF Symbols has no squat, push-up or plank, so these are drawn here in the same style.
    var figure: (head: CGPoint, limbs: [[CGPoint]]) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        switch self {
        case .squats:
            return (p(13, 4.5), [[p(11.5, 8), p(7, 13.5), p(14, 14), p(13, 20.5), p(16, 20.5)],
                                 [p(11.5, 8.5), p(19, 9.5)]])
        case .pushUps:
            return (p(20, 9), [[p(17, 11.5), p(2.5, 17.5)],
                               [p(17, 11.5), p(17, 19.5)]])
        case .plank:
            return (p(20, 12.5), [[p(17, 15), p(2.5, 18.5)],
                                  [p(17, 15), p(16.5, 19.5), p(21, 19.5)]])
        }
    }

    var goal: String {
        switch self {
        case .squats: "10 squats"
        case .pushUps: "10 push-ups"
        case .plank: "30s plank"
        }
    }

    /// Timed exercises count down; rep exercises wait for Done.
    var seconds: Int? { self == .plank ? 30 : nil }
}

struct ExerciseFigure: View {
    let exercise: Exercise

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 24
            let figure = exercise.figure
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale, y: p.y * scale) }
            var limbs = Path()
            for limb in figure.limbs {
                limbs.addLines(limb.map(point))
            }
            context.stroke(limbs, with: .foreground,
                           style: StrokeStyle(lineWidth: 2.6 * scale, lineCap: .round, lineJoin: .round))
            let head = point(figure.head), radius = 2.3 * scale
            context.fill(Path(ellipseIn: CGRect(x: head.x - radius, y: head.y - radius, width: radius * 2, height: radius * 2)),
                         with: .foreground)
        }
        .accessibilityHidden(true)
    }
}
