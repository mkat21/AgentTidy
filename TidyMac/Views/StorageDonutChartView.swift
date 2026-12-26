import SwiftUI

/// Ring-sector shape in SwiftUI coordinates (12 o'clock is -90°, clockwise on screen is `clockwise: false`).
struct DonutSliceShape: Shape {
    var startDegrees: Double
    var endDegrees: Double
    var innerRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * innerRatio
        var path = Path()
        path.addArc(
            center: center,
            radius: outer,
            startAngle: .degrees(startDegrees),
            endAngle: .degrees(endDegrees),
            clockwise: false
        )
        path.addArc(
            center: center,
            radius: inner,
            startAngle: .degrees(endDegrees),
            endAngle: .degrees(startDegrees),
            clockwise: true
        )
        path.closeSubpath()
        return path
    }
}

/// Interactive category-wise donut chart. Hovering pops out a slice and updates the centre readout;
/// clicking filters to that category (clicking again or clicking the centre clears the filter).
struct StorageDonutChartView: View {
    private struct Wedge: Identifiable {
        var id: String { slice.id }
        var slice: StorageSlice
        /// Clockwise offset in degrees from 12 o'clock (`0..<360`).
        var startCW: Double
        var endCW: Double
    }

    let slices: [StorageSlice]
    let totalBytes: Int64
    let centerTitle: String
    @Binding var selectedCategory: StorageCategory?
    @Binding var hoveredCategory: StorageCategory?

    private let innerRatio: CGFloat = 0.56
    private let popOutDistance: CGFloat = 6

    private var wedges: [Wedge] {
        let nonEmpty = slices.filter { $0.bytes > 0 }
        let sum = nonEmpty.reduce(Int64(0)) { $0 + $1.bytes }
        guard !nonEmpty.isEmpty, sum > 0 else { return [] }

        let minSweep: Double = nonEmpty.count > 1 ? min(3.0, 300.0 / Double(nonEmpty.count)) : 360.0
        let distributable = max(0, 360.0 - minSweep * Double(nonEmpty.count))

        var cursor = 0.0
        return nonEmpty.enumerated().map { index, slice in
            let sweep = (index == nonEmpty.count - 1)
                ? (360.0 - cursor)
                : (minSweep + distributable * (Double(slice.bytes) / Double(sum)))
            let wedge = Wedge(slice: slice, startCW: cursor, endCW: cursor + sweep)
            cursor += sweep
            return wedge
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height) - popOutDistance * 2 - 4
            let ringSize = max(60, side)
            let innerDiameter = ringSize * innerRatio

            ZStack {
                if wedges.isEmpty {
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: (ringSize - innerDiameter) / 2)
                        .frame(width: ringSize, height: ringSize)

                    centerReadout(
                        title: "No Scan Yet",
                        value: "—",
                        subtitle: "Click Scan",
                        titleColor: .secondary,
                        maxWidth: innerDiameter * 0.86
                    )
                } else if wedges.count == 1, let only = wedges.first {
                    Circle()
                        .strokeBorder(only.slice.category.color, lineWidth: (ringSize - innerDiameter) / 2)
                        .frame(width: ringSize, height: ringSize)
                        .onHover { inside in
                            hoveredCategory = inside ? only.slice.category : nil
                        }
                        .onTapGesture {
                            selectedCategory = (selectedCategory == only.slice.category) ? nil : only.slice.category
                        }

                    centerOverlay(innerDiameter: innerDiameter)
                } else {
                    ForEach(wedges) { wedge in
                        let cat = wedge.slice.category
                        let isHot = (cat == hoveredCategory || cat == selectedCategory)
                        let isDimmed = (selectedCategory != nil && cat != selectedCategory && cat != hoveredCategory)
                        let midRad = (-90.0 + (wedge.startCW + wedge.endCW) / 2.0) * .pi / 180.0
                        let offsetX = isHot ? cos(midRad) * popOutDistance : 0
                        let offsetY = isHot ? sin(midRad) * popOutDistance : 0
                        let shape = DonutSliceShape(
                            startDegrees: -90.0 + wedge.startCW,
                            endDegrees: -90.0 + wedge.endCW,
                            innerRatio: innerRatio
                        )

                        shape
                            .fill(cat.color.opacity(isDimmed ? 0.28 : 1.0))
                            .overlay(
                                shape.stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.6)
                            )
                            .shadow(
                                color: Color.black.opacity(isHot ? 0.22 : 0),
                                radius: isHot ? 6 : 0,
                                x: 0,
                                y: 2
                            )
                            .frame(width: ringSize, height: ringSize)
                            .offset(x: offsetX, y: offsetY)
                            .zIndex(isHot ? 2 : 1)
                            .contentShape(shape)
                            .onHover { inside in
                                withAnimation(.spring(duration: 0.18)) {
                                    if inside {
                                        hoveredCategory = cat
                                    } else if hoveredCategory == cat {
                                        hoveredCategory = nil
                                    }
                                }
                            }
                            .onTapGesture {
                                withAnimation(.spring(duration: 0.2)) {
                                    selectedCategory = (selectedCategory == cat) ? nil : cat
                                }
                            }
                            .help("\(cat.displayName): \(PathHelpers.formatBytes(wedge.slice.bytes)) (\(StorageFormatting.percentString(wedge.slice.fraction)))")
                    }

                    centerOverlay(innerDiameter: innerDiameter)
                        .zIndex(3)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }

    @ViewBuilder
    private func centerOverlay(innerDiameter: CGFloat) -> some View {
        let focused = slices.first(where: { $0.category == hoveredCategory })
            ?? slices.first(where: { $0.category == selectedCategory })

        ZStack {
            Circle()
                .fill(Color.clear)
                .contentShape(Circle())
                .frame(width: innerDiameter, height: innerDiameter)
                .onTapGesture {
                    if selectedCategory != nil {
                        withAnimation(.spring(duration: 0.2)) {
                            selectedCategory = nil
                        }
                    }
                }

            if let focused {
                let sub = (hoveredCategory == nil && selectedCategory == focused.category)
                    ? "\(StorageFormatting.percentString(focused.fraction)) · clear"
                    : StorageFormatting.percentString(focused.fraction)
                centerReadout(
                    title: focused.category.displayName,
                    value: PathHelpers.formatBytes(focused.bytes),
                    subtitle: sub,
                    titleColor: focused.category.color,
                    maxWidth: innerDiameter * 0.86
                )
            } else {
                centerReadout(
                    title: centerTitle,
                    value: PathHelpers.formatBytes(totalBytes),
                    subtitle: "Click slice to filter",
                    titleColor: .secondary,
                    maxWidth: innerDiameter * 0.86
                )
            }
        }
    }

    private func centerReadout(
        title: String,
        value: String,
        subtitle: String,
        titleColor: Color,
        maxWidth: CGFloat
    ) -> some View {
        VStack(spacing: 1) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(titleColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: maxWidth)
        .allowsHitTesting(false)
    }
}

/// Thin rounded horizontal bar showing a fractional usage value.
struct UsageBarView: View {
    let fraction: Double
    let color: Color
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            let clamped = max(0, min(1, fraction))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))
                if clamped > 0 {
                    Capsule()
                        .fill(color)
                        .frame(width: max(height, proxy.size.width * clamped))
                }
            }
        }
        .frame(height: height)
    }
}
