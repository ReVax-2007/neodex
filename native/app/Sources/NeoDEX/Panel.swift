// neoDEX's panel look in SwiftUI: a thin top rule with an accent tick, tracked caps labels,
// label-over-value cells, bars and charts. Matches src/app.css.

import SwiftUI

enum Type {
    static let label: CGFloat = 10
    static let meta: CGFloat = 11
    static let body: CGFloat = 12
    static let value: CGFloat = 15
    static let clock: CGFloat = 44

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
    static func mono(_ size: CGFloat) -> Font { .system(size: size, design: .monospaced) }
}

/// A panel: rule along the top, a short accent tick at its left, the panel surface.
struct Panel<Content: View>: View {
    @EnvironmentObject var ui: UIModel
    let title: String
    var detail: String = ""
    var grow = false
    @ViewBuilder var content: Content

    var body: some View {
        let p = ui.palette
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title.uppercased()).tracking(1.4).foregroundColor(p.accentDim)
                Spacer(minLength: 8)
                Text(detail).foregroundColor(p.muted).lineLimit(1).truncationMode(.tail)
            }
            .font(Type.ui(Type.label))
            .padding(.bottom, 8)
            content
        }
        .padding(EdgeInsets(top: 8, leading: 12, bottom: 12, trailing: 12))
        .frame(maxWidth: .infinity, maxHeight: grow ? .infinity : nil, alignment: .topLeading)
        .background(p.panel)
        .overlay(alignment: .top) {
            ZStack(alignment: .leading) {
                Rectangle().fill(p.lineHi).frame(height: 1)
                Rectangle().fill(p.accent).frame(width: 18, height: 1)
            }
        }
    }
}

/// UPTIME over 1:09:51.
struct Cell: View {
    @EnvironmentObject var ui: UIModel
    let label: String
    let value: String
    var minor = false
    var trailing = false
    var tint: Color?

    var body: some View {
        let p = ui.palette
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            Text(label.uppercased()).font(Type.ui(Type.label)).tracking(1).foregroundColor(p.muted)
            Text(value)
                .font(Type.ui(minor ? Type.body : Type.value))
                .monospacedDigit()
                .foregroundColor(tint ?? (minor ? p.muted : p.text))
                .lineLimit(1)
        }
    }
}

/// Cells spread across the row, first at the left, last at the right.
struct Cells<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(alignment: .top, spacing: 8) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .padding(.bottom, 10)
    }
}

/// Spacers between cells, like `justify-content: space-between`.
struct Gap: View {
    var body: some View { Spacer(minLength: 8) }
}

struct Bar: View {
    @EnvironmentObject var ui: UIModel
    let fraction: Double
    var height: CGFloat = 4
    var color: Color?

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(ui.palette.accentFaint)
                Rectangle().fill(color ?? ui.palette.accent)
                    .frame(width: g.size.width * min(1, max(0, fraction)))
                    .animation(.easeOut(duration: 0.6), value: fraction)
            }
        }
        .frame(height: height)
    }
}

/// A small line chart, newest value at the right, with faint guide lines. The first series
/// is drawn in the accent colour with a fill; others are lines in their own colour.
struct LineChart: View {
    @EnvironmentObject var ui: UIModel
    let series: [([Double], Color?)]
    let max: Double
    var height: CGFloat = 40

    init(data: [Double], max: Double, height: CGFloat = 40) {
        self.init(series: [(data, nil)], max: max, height: height)
    }

    init(series: [([Double], Color?)], max: Double, height: CGFloat = 40) {
        self.series = series
        self.max = max
        self.height = height
    }

    var body: some View {
        let p = ui.palette
        Canvas { ctx, size in
            for i in 1..<4 {
                let y = (size.height / 4 * CGFloat(i)).rounded() + 0.5
                var guide = Path()
                guide.move(to: CGPoint(x: 0, y: y))
                guide.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(guide, with: .color(p.accentFaint), lineWidth: 1)
            }
            let top = Swift.max(max, 1e-9)
            for (n, (data, color)) in series.enumerated() where data.count > 1 {
                    let step = size.width / CGFloat(Swift.max(data.count, 2) - 1)
                var line = Path()
                for (i, v) in data.enumerated() {
                    let pt = CGPoint(x: CGFloat(i) * step, y: size.height - CGFloat(Swift.min(v, top) / top) * (size.height - 2) - 1)
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                ctx.stroke(line, with: .color(color ?? p.accent), lineWidth: 1.4)
                if n == 0 {
                    var fill = line
                    fill.addLine(to: CGPoint(x: size.width, y: size.height))
                    fill.addLine(to: CGPoint(x: 0, y: size.height))
                    fill.closeSubpath()
                    ctx.fill(fill, with: .color((color ?? p.accent).opacity(0.1)))
                }
            }
        }
        .frame(height: height)
    }
}
