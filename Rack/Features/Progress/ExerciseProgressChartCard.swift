import Charts
import SwiftUI

struct ExerciseProgressChartCard: View, Equatable {
    private struct DisplayPoint {
        let date: Date
        let weight: Double
        /// Where the area fill starts: the bottom of the fitted y-axis, not zero.
        let floor: Double
    }

    /// How the x-axis steps through the chart's dates, and how it labels each step.
    struct DateAxis {
        let component: Calendar.Component
        let count: Int
        let format: Date.FormatStyle
    }

    let chartPoints: [ExerciseProgressChartPoint]
    let weightUnit: WeightUnit

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.chartPoints == rhs.chartPoints && lhs.weightUnit == rhs.weightUnit
    }

    /// Fits the y-axis to the weights, so a gain from 185 to 205 reads as a climb rather
    /// than a flat line near the top of a zero-based axis. The range never drops below
    /// zero and keeps some height when every weight is the same.
    static func yDomain(for weights: [Double]) -> ClosedRange<Double> {
        guard let low = weights.min(), let high = weights.max() else { return 0...1 }
        let span = max(high - low, high * 0.1, 1)
        return max(0, low - span * 0.25)...(high + span * 0.15)
    }

    /// Steps the x-axis so the dates shown get a handful of labels: days or weeks for
    /// about a month of sets, months within a year, and years for long histories.
    static func dateAxis(for dates: [Date]) -> DateAxis {
        guard let first = dates.min(), let last = dates.max() else {
            return DateAxis(component: .month, count: 1, format: .dateTime.month(.abbreviated))
        }
        let monthDay = Date.FormatStyle.dateTime.month(.abbreviated).day()
        let month = Date.FormatStyle.dateTime.month(.abbreviated)
        switch last.timeIntervalSince(first) / 86_400 {
        case ..<8: return DateAxis(component: .day, count: 2, format: monthDay)
        case ..<22: return DateAxis(component: .weekOfYear, count: 1, format: monthDay)
        case ..<46: return DateAxis(component: .weekOfYear, count: 2, format: monthDay)
        case ..<121: return DateAxis(component: .month, count: 1, format: month)
        case ..<241: return DateAxis(component: .month, count: 2, format: month)
        case ..<401: return DateAxis(component: .month, count: 3, format: month)
        case ..<801: return DateAxis(component: .month, count: 6, format: month.year(.twoDigits))
        default: return DateAxis(component: .year, count: 1, format: .dateTime.year())
        }
    }

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Max Weight Over Time (\(weightUnit.symbol))")
                    .font(.subheadline.bold())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Max weight over time, in \(weightUnit.spokenName)")

                if chartPoints.count < 2 {
                    VStack(spacing: 8) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text("Not enough data yet")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Log sets in at least 2 chart periods to see your trend.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    let weights = chartPoints.map { $0.displayWeight(unit: weightUnit) }
                    let yDomain = Self.yDomain(for: weights)
                    let dateAxis = Self.dateAxis(for: chartPoints.map(\.date))
                    let displayPoints = zip(chartPoints, weights).map { point, weight in
                        DisplayPoint(date: point.date, weight: weight, floor: yDomain.lowerBound)
                    }
                    // Not drawn on the chart; VoiceOver's chart description names the axis with it.
                    let weightAxisName = "Weight in \(weightUnit.spokenName)"
                    Chart {
                        AreaPlot(displayPoints,
                                 x: .value("Date", \.date),
                                 yStart: .value("Axis Floor", \.floor),
                                 yEnd: .value(weightAxisName, \.weight))
                            .foregroundStyle(
                                LinearGradient(colors: [.blue.opacity(0.3), .clear],
                                               startPoint: .top, endPoint: .bottom)
                            )
                            .interpolationMethod(.catmullRom)
                        LinePlot(displayPoints,
                                 x: .value("Date", \.date),
                                 y: .value(weightAxisName, \.weight))
                            .foregroundStyle(Color.blue)
                            .interpolationMethod(.catmullRom)
                        if chartPoints.count <= 60 {
                            PointPlot(displayPoints,
                                      x: .value("Date", \.date),
                                      y: .value(weightAxisName, \.weight))
                                .foregroundStyle(Color.blue)
                                .symbolSize(30)
                        }
                    }
                    .chartYScale(domain: yDomain)
                    .chartYAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) {
                            AxisGridLine().foregroundStyle(.white.opacity(0.08))
                            // No foregroundStyle here: on iOS 27 a styled y-axis label isn't
                            // drawn at all. The default is already secondary.
                            AxisValueLabel()
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .stride(by: dateAxis.component, count: dateAxis.count)) {
                            AxisGridLine().foregroundStyle(.white.opacity(0.08))
                            AxisTick().foregroundStyle(.clear)
                            AxisValueLabel(format: dateAxis.format)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .accessibilityLabel("Maximum weight over time in \(weightUnit.spokenName)")
                    .frame(height: 200)
                }
            }
        }
    }
}
