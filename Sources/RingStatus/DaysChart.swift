import SwiftUI

/// The last fourteen days of one panel row, today last.
struct DaysChart {
    enum Style { case bars, line }

    let days: [Date]
    let values: [Double?]
    let color: Color
    var style = Style.bars
    /// A word on each day, shown before its date.
    var notes: [String?]?
    let label: (Double) -> String

    /// One day has nothing to compare with.
    var isWorthShowing: Bool { values.compactMap { $0 }.count > 1 }

    /// Each value's height from 0 (bottom) to 1 (top), and where the bars start.
    /// Bars start at zero so their lengths compare honestly; a line uses the range of its values.
    var scale: (base: Double, heights: [Double?]) {
        let known = values.compactMap { $0 }
        guard let lowest = known.min(), let highest = known.max() else { return (0, values.map { _ in nil }) }
        let isBars = style == .bars
        let low = isBars ? min(0, lowest) : lowest
        let high = isBars ? max(0, highest) : highest
        guard high > low else { return (0, values.map { $0.map { _ in isBars ? 0 : 0.5 } }) }
        return (isBars ? -low / (high - low) : 0, values.map { $0.map { ($0 - low) / (high - low) } })
    }
}

extension View {
    /// Sets the index of the day under the pointer; nil when it leaves.
    func onHoverDay(_ index: Binding<Int?>, count: Int, width: CGFloat) -> some View {
        contentShape(Rectangle()).onContinuousHover { phase in
            switch phase {
            case .active(let point):
                index.wrappedValue = min(count - 1, max(0, Int((point.x / width * CGFloat(count)).rounded(.down))))
            case .ended:
                index.wrappedValue = nil
            }
        }
    }
}

/// Takes the place of the scores, so nothing in the panel moves. One value above it: today's, or the day's under the pointer.
struct DaysChartView: View {
    /// Only for VoiceOver; on screen the highlighted row names the chart.
    let title: String
    let chart: DaysChart
    @State private var hoveredIndex: Int?

    private var shownIndex: Int { hoveredIndex ?? chart.days.count - 1 }
    private var shownDay: String {
        let day = shownIndex == chart.days.count - 1 ? "Today" : chart.days[shownIndex].formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(Format.locale))
        return [chart.notes?[shownIndex], day].compactMap { $0 }.joined(separator: " · ")
    }

    private var shownValue: String { chart.values[shownIndex].map(chart.label) ?? "—" }

    var body: some View {
        VStack(spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                Text(shownValue)
                    .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                Spacer()
                Text(shownDay)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(title), \(shownDay), \(shownValue)")
            GeometryReader { geometry in
                Canvas(renderer: draw)
                    .onHoverDay($hoveredIndex, count: chart.days.count, width: geometry.size.width)
            }
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
    }

    /// Drawn like the score rings: strong color, rounded ends, a faint track. Only a day under the pointer dims the others.
    private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
        let (base, heights) = chart.scale
        let gap: CGFloat = 8
        // The outer bars touch the edges, in line with the text above and the rows below.
        let barWidth = (size.width + gap) / CGFloat(heights.count) - gap
        func left(_ index: Int) -> CGFloat { CGFloat(index) * (barWidth + gap) }
        switch chart.style {
        case .bars:
            func bar(_ index: Int, top: CGFloat, height: CGFloat) -> Path {
                Path(roundedRect: CGRect(x: left(index), y: top, width: barWidth, height: height), cornerRadius: min(3.5, height / 2))
            }
            if base > 0 {
                // Zero, when bars go both ways: the user's usual temperature.
                context.fill(Path(CGRect(x: 0, y: (1 - base) * size.height - 0.5, width: size.width, height: 1)), with: .color(.primary.opacity(0.15)))
            }
            for (index, height) in heights.enumerated() {
                if base == 0 { context.fill(bar(index, top: 0, height: size.height), with: .color(.primary.opacity(0.06))) }
                guard let height else { continue }
                // A value at the baseline still gets a visible mark.
                let length = max(4, abs(height - base) * size.height)
                let start = (1 - base) * size.height
                let top = min(max(0, height >= base ? start - length : start), size.height - length)
                let isDimmed = hoveredIndex != nil && hoveredIndex != index
                context.fill(bar(index, top: top, height: length), with: .color(chart.color.opacity(isDimmed ? 0.4 : 1)))
            }
        case .line:
            let points = heights.enumerated().map { index, height in
                height.map { CGPoint(x: left(index) + barWidth / 2, y: 6 + (size.height - 16) * (1 - $0)) }
            }
            // A missing day breaks the line.
            for run in points.split(separator: nil).map({ $0.compactMap { $0 } }) {
                var line = Path()
                line.move(to: run[0])
                for (from, to) in zip(run, run.dropFirst()) {
                    let middle = (from.x + to.x) / 2
                    line.addCurve(to: to, control1: CGPoint(x: middle, y: from.y), control2: CGPoint(x: middle, y: to.y))
                }
                if run.count == 1 { line.addLine(to: run[0]) }
                var area = line
                area.addLine(to: CGPoint(x: run.last!.x, y: size.height))
                area.addLine(to: CGPoint(x: run[0].x, y: size.height))
                area.closeSubpath()
                let fade = Gradient(stops: [(0, 0.28), (0.3, 0.2), (0.6, 0.08), (0.85, 0.02), (1, 0)].map { .init(color: chart.color.opacity($0.1), location: $0.0) })
                context.fill(area, with: .linearGradient(fade, startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(line, with: .color(chart.color), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            if let hoveredIndex, let point = points[hoveredIndex] {
                let dot = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
                context.fill(dot, with: .color(chart.color))
                context.stroke(dot, with: .color(.primary), lineWidth: 2)
            }
        }
    }
}
