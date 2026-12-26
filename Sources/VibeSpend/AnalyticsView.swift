import SwiftUI
import VibeSpendCore

/// "Аналитика" inside the History tab: month navigation, summary with a
/// month-over-month comparison, expenses by category (donut + legend) and
/// incomes by source (bars + legend).
struct AnalyticsView: View {
    let store: ExpenseStore
    @State private var monthStart: Date?

    private static let palette: [Color] = [
        Color(red: 0.30, green: 0.52, blue: 0.95),
        Color(red: 0.94, green: 0.45, blue: 0.35),
        Color(red: 0.30, green: 0.72, blue: 0.48),
        Color(red: 0.93, green: 0.66, blue: 0.25),
        Color(red: 0.62, green: 0.47, blue: 0.90),
        Color(red: 0.25, green: 0.70, blue: 0.80),
        Color(red: 0.88, green: 0.42, blue: 0.68),
        Color(red: 0.55, green: 0.60, blue: 0.30),
    ]

    private var effectiveMonthStart: Date {
        monthStart ?? store.monthStart(containing: Date())
    }

    var body: some View {
        let start = effectiveMonthStart
        let summary = store.monthSummary(forMonthStart: start)
        let expenses = store.expensesByCategory(inMonthOf: start)
        let incomes = store.incomeBySource(inMonthOf: start)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                monthSwitcher(current: start)
                if summary.expenseMinor == 0 && summary.incomeMinor == 0 {
                    emptyState
                } else {
                    summaryCard(summary)
                    if !expenses.isEmpty {
                        breakdownCard(title: "Расходы по категориям", slices: expenses, showDonut: true)
                    }
                    if !incomes.isEmpty {
                        breakdownCard(title: "Доходы по источникам", slices: incomes, showDonut: false)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Month switcher

    private func monthSwitcher(current: Date) -> some View {
        let latest = store.monthStart(containing: Date())
        let canGoForward = current < latest
        return HStack {
            Button {
                monthStart = store.shiftMonth(current, by: -1)
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Предыдущий месяц")

            Spacer()

            Text(Formatters.monthTitle(current))
                .font(.system(size: 13, weight: .bold))

            Spacer()

            Button {
                monthStart = store.shiftMonth(current, by: 1)
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(!canGoForward)
            .opacity(canGoForward ? 1 : 0.3)
            .help("Следующий месяц")
        }
        .padding(.horizontal, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "chart.pie")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
            Text("За этот месяц нет данных")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }

    // MARK: - Summary card

    private func summaryCard(_ summary: MonthSummary) -> some View {
        let calendar = Calendar.current
        let now = Date()
        let latest = store.monthStart(containing: now)
        let daysInMonth = calendar.range(of: .day, in: .month, for: summary.monthStart)?.count ?? 30
        let isCurrent = summary.monthStart == latest
        let elapsedDays = isCurrent ? max(1, min(calendar.component(.day, from: now), daysInMonth)) : daysInMonth
        let average = summary.expenseMinor / elapsedDays
        let forecast = average * daysInMonth

        return VStack(alignment: .leading, spacing: 6) {
            summaryRow("Расходы", AmountFormatter.string(minor: summary.expenseMinor, symbol: store.currencySymbol))
            summaryRow(
                "Доходы",
                AmountFormatter.string(minor: summary.incomeMinor, symbol: store.currencySymbol),
                color: summary.incomeMinor > 0 ? .green : .secondary
            )
            Divider().opacity(0.6)
            summaryRow(
                "Баланс",
                store.signedString(minor: summary.netMinor),
                color: summary.netMinor > 0 ? .green : .primary,
                weight: .bold
            )

            comparisonRow(summary)

            HStack(alignment: .top, spacing: 8) {
                captionBlock(title: "В среднем в день", value: AmountFormatter.string(minor: average, symbol: store.currencySymbol))
                Spacer(minLength: 4)
                if isCurrent && summary.expenseMinor > 0 {
                    captionBlock(
                        title: "Прогноз на месяц",
                        value: AmountFormatter.string(minor: forecast, symbol: store.currencySymbol),
                        alignment: .trailing
                    )
                }
            }
            .padding(.top, 2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    @ViewBuilder
    private func comparisonRow(_ summary: MonthSummary) -> some View {
        if let fraction = summary.expenseChangeFraction {
            let percent = Int((abs(fraction) * 100).rounded())
            let unchanged = summary.expenseChangeMinor == 0
            let up = summary.expenseChangeMinor > 0
            HStack(spacing: 4) {
                Image(systemName: unchanged ? "equal.circle" : (up ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill"))
                    .font(.system(size: 10))
                Text(unchanged ? "Расходы как в прошлом месяце" : "Расходы \(up ? "выросли" : "снизились") на \(percent)% к прошлому месяцу")
                    .font(.system(size: 10))
                    .lineLimit(2)
                Spacer(minLength: 2)
            }
            .foregroundStyle(unchanged ? Color.secondary : (up ? Color.orange : Color.green))
            .padding(.top, 1)
        } else if summary.expenseMinor > 0 {
            Text("В прошлом месяце расходов не было — сравнивать не с чем")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }

    private func summaryRow(_ title: String, _ value: String, color: Color = .primary, weight: Font.Weight = .semibold) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer(minLength: 6)
            Text(value)
                .font(.system(size: 13, weight: weight))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }

    private func captionBlock(title: String, value: String, alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(value)
                .font(.system(size: 11, weight: .semibold))
                .monospacedDigit()
        }
    }

    // MARK: - Breakdown card

    private func breakdownCard(title: String, slices: [CategorySlice], showDonut: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            if showDonut {
                donut(total: slices.reduce(0) { $0 + $1.amountMinor }, segments: segments(for: slices))
            }
            ForEach(Array(slices.enumerated()), id: \.element.id) { index, slice in
                sliceRow(slice, color: color(at: index), showBar: !showDonut)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func segments(for slices: [CategorySlice]) -> [(start: CGFloat, end: CGFloat)] {
        let total = slices.reduce(0) { $0 + $1.amountMinor }
        guard total > 0 else { return [] }
        let gap: CGFloat = slices.count > 1 ? 0.006 : 0
        var result: [(start: CGFloat, end: CGFloat)] = []
        var running: CGFloat = 0
        for slice in slices {
            let fraction = CGFloat(slice.amountMinor) / CGFloat(total)
            let start = running
            let end = running + fraction
            result.append((start: start, end: max(start, end - gap)))
            running = end
        }
        return result
    }

    private func donut(total: Int, segments: [(start: CGFloat, end: CGFloat)]) -> some View {
        ZStack {
            Circle()
                .stroke(Color.primary.opacity(0.07), lineWidth: 15)
                .padding(7)
            ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                Circle()
                    .trim(from: segment.start, to: segment.end)
                    .stroke(color(at: index), style: StrokeStyle(lineWidth: 15, lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                    .padding(7)
            }
            VStack(spacing: 1) {
                Text("Расходы")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Text(AmountFormatter.string(minor: total, symbol: store.currencySymbol))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .frame(width: 86)
        }
        .frame(width: 136, height: 136)
        .frame(maxWidth: .infinity)
    }

    private func sliceRow(_ slice: CategorySlice, color: Color, showBar: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(slice.emoji)
                    .font(.system(size: 13))
                Text(slice.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(AmountFormatter.string(minor: slice.amountMinor, symbol: store.currencySymbol))
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                Text("\(Int((slice.share * 100).rounded()))%")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(width: 32, alignment: .trailing)
            }
            if showBar {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        Capsule()
                            .fill(color)
                            .frame(width: geometry.size.width * min(max(CGFloat(slice.share), 0), 1))
                    }
                }
                .frame(height: 4)
            }
        }
    }

    private func color(at index: Int) -> Color {
        Self.palette[index % Self.palette.count]
    }
}
