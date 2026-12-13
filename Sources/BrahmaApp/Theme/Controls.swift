import SwiftUI
import AppKit
import BrahmaAppModel

// Controls: dense table rows, buttons, fields, avatar, map grid, split divider.

// MARK: - Tables

/// Dense table row: 22–24 pt, zebra striping (`bg2` / #1D252E), hover `bg3`, selected `bg4` + 2 pt accent left bar.
struct TableRowStyle: ViewModifier {
    let index: Int
    let selected: Bool
    var height: CGFloat = BrahmaTheme.rowHeight
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, BrahmaTheme.spaceS)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .background(background)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(BrahmaTheme.accent).frame(width: 2) }
            }
            .contentShape(Rectangle())
            .onHover { inside in withAnimation(BrahmaTheme.fast) { hovered = inside } }
    }

    private var background: Color {
        if selected { return BrahmaTheme.bg4 }
        if hovered { return BrahmaTheme.bg3 }
        return index.isMultiple(of: 2) ? BrahmaTheme.bg2 : BrahmaTheme.zebra
    }
}

extension View {
    /// Zebra-striped dense table row; `index` picks the stripe.
    func tableRow(index: Int, selected: Bool = false, height: CGFloat = BrahmaTheme.rowHeight) -> some View {
        modifier(TableRowStyle(index: index, selected: selected, height: height))
    }
}

/// Uppercase `text2` column header label for a `bg3` table header row.
/// With `sorted` set, the header shows an arrow for the direction (`true` = ascending); with `action` it is a button.
struct ColumnHeader: View {
    let title: ThemeText
    var sorted: Bool?
    var action: (() -> Void)?

    init(themeTitle title: ThemeText, sorted: Bool? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.sorted = sorted
        self.action = action
    }

    init(_ title: StaticString, sorted: Bool? = nil, action: (() -> Void)? = nil) {
        self.init(themeTitle: ThemeText(title), sorted: sorted, action: action)
    }

    init(_ title: Shown, sorted: Bool? = nil, action: (() -> Void)? = nil) {
        self.init(themeTitle: .shown(title), sorted: sorted, action: action)
    }

    var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .accessibilityLabel("Sort by ", shown: title)
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 3) {
            CapsLabel(themeText: title, color: sorted == nil ? BrahmaTheme.text2 : BrahmaTheme.text0)
            if let sorted {
                Image(systemName: sorted ? "chevron.up" : "chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(BrahmaTheme.text0)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Segmented control

/// Segmented control (LOW | BALANCED | MAX, EVERYTHING | IMPORTANT | AUTO): uppercase labels, accent for the selected one.
/// Plan G11: the titles are engine literals (drawn upper case) or `Shown` (drawn exactly as gated, never re-cased); the
/// label is an engine literal.
struct Segmented<Value: Hashable>: View {
    let options: [(Value, ThemeText)]
    let selection: Value
    let label: Shown
    let select: (Value) -> Void

    init(options: [(Value, StaticString)], selection: Value, label: StaticString, select: @escaping (Value) -> Void) {
        self.options = options.map { ($0.0, ThemeText($0.1)) }
        self.selection = selection; self.label = Shown.engine(label); self.select = select
    }

    init(options: [(Value, Shown)], selection: Value, label: StaticString, select: @escaping (Value) -> Void) {
        self.options = options.map { ($0.0, ThemeText.shown($0.1)) }
        self.selection = selection; self.label = Shown.engine(label); self.select = select
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, entry in
                let (value, title) = entry
                let selected = value == selection
                if index > 0 { Hairline(axis: .vertical, color: BrahmaTheme.lineStrong) }
                Button { if !selected { select(value) } } label: {
                    title.text(uppercased: true)
                        .font(BrahmaTheme.label)
                        .tracking(BrahmaTheme.labelTracking)
                        .foregroundStyle(selected ? Color.white : BrahmaTheme.text1)
                        .padding(.horizontal, 9)
                        .frame(height: 20)
                        .background(selected ? BrahmaTheme.accent : BrahmaTheme.bg3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(shown: title)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: BrahmaTheme.radius))
        .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.lineStrong, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(shown: label)
        .help(shown: label)
    }
}

// MARK: - Buttons and fields

/// Small bordered button; `primary` = accent fill.
struct BrahmaButtonStyle: ButtonStyle {
    var primary = false
    /// The emergency stop (Task 7c): a `danger` fill.
    var danger = false

    func makeBody(configuration: Configuration) -> some View {
        StyledButton(configuration: configuration, primary: primary, danger: danger)
    }

    private struct StyledButton: View {
        let configuration: ButtonStyleConfiguration
        let primary: Bool
        let danger: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 11, weight: .medium))
                .labelStyle(CompactLabelStyle())
                .foregroundStyle(primary || danger ? Color.white : BrahmaTheme.text0)
                .padding(.horizontal, 10)
                .frame(minHeight: 22)
                .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(fill))
                .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius)
                    .strokeBorder(danger ? BrahmaTheme.danger : primary ? BrahmaTheme.accent : BrahmaTheme.lineStrong, lineWidth: 1))
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { inside in withAnimation(BrahmaTheme.fast) { hovered = inside } }
        }

        private var fill: Color {
            if danger { return configuration.isPressed || hovered ? BrahmaTheme.danger.opacity(0.8) : BrahmaTheme.danger }
            if primary { return configuration.isPressed ? BrahmaTheme.accentDim : BrahmaTheme.accent }
            if configuration.isPressed { return BrahmaTheme.bg4 }
            return hovered && isEnabled ? BrahmaTheme.bg4 : BrahmaTheme.bg3
        }
    }
}

private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 9, weight: .bold))
            configuration.title
        }
    }
}

extension ButtonStyle where Self == BrahmaButtonStyle {
    static var brahma: BrahmaButtonStyle { BrahmaButtonStyle() }
    static var brahmaPrimary: BrahmaButtonStyle { BrahmaButtonStyle(primary: true) }
    static var brahmaDanger: BrahmaButtonStyle { BrahmaButtonStyle(danger: true) }
}

/// Bordered `bg2` input field (apply to a `TextField`).
struct FieldStyle: ViewModifier {
    var focused = false
    /// A 22 pt field for a panel header strip (mono, tighter padding).
    var compact = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(compact ? BrahmaTheme.monoSmall : BrahmaTheme.bodyLarge)
            .foregroundStyle(BrahmaTheme.text0)
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 3 : 6)
            .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(BrahmaTheme.bg2))
            .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius)
                .strokeBorder(focused ? BrahmaTheme.accent : BrahmaTheme.lineStrong, lineWidth: 1))
    }
}

extension View {
    func brahmaField(focused: Bool = false, compact: Bool = false) -> some View {
        modifier(FieldStyle(focused: focused, compact: compact))
    }
}

// MARK: - Avatar and map grid

/// 20 pt monogram square, colored by role family.
struct MonogramAvatar: View {
    var monogram: String = ""
    /// Plan G12b: a monogram the model holds (a chat sender's handle), drawn through the gate in place of `monogram`.
    var gatedMonogram: CompanyText? = nil
    let color: Color
    var size: CGFloat = BrahmaTheme.avatar
    /// Plan G12a: the company's gate (from the window's root); a monogram comes from a handle.
    @Environment(\.displayGate) private var gate

    var body: some View {
        Text(shown: gatedMonogram.map { gate.line($0) } ?? gate.line(monogram))
            .font(.system(size: size * 0.45, weight: .bold, design: .monospaced))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(color.opacity(0.18)))
            .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(color.opacity(0.6), lineWidth: 1))
            .accessibilityHidden(true)
    }
}

/// Map placeholder background: `bg0` with `#18202A` grid lines every 24 pt.
struct GridBackground: View {
    var spacing: CGFloat = 24

    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x: CGFloat = 0
            while x <= size.width { path.addRect(CGRect(x: x, y: 0, width: 1, height: size.height)); x += spacing }
            var y: CGFloat = 0
            while y <= size.height { path.addRect(CGRect(x: 0, y: y, width: size.width, height: 1)); y += spacing }
            context.fill(path, with: .color(BrahmaTheme.mapGrid))
        }
        .background(BrahmaTheme.bg0)
    }
}

// MARK: - Split divider

/// 1 px `line` divider with a wider invisible grab area; dragging resizes the pane before it
/// (`axis: .vertical` = side-by-side panes, `.horizontal` = stacked panes).
struct SplitDivider: View {
    @Binding var width: CGFloat
    let range: ClosedRange<CGFloat>
    var axis: Axis = .vertical
    @State private var start: CGFloat?

    init(width: Binding<CGFloat>, range: ClosedRange<CGFloat>, axis: Axis = .vertical) {
        _width = width
        self.range = range
        self.axis = axis
    }

    var body: some View {
        Hairline(axis: axis)
            .overlay {
                Color.clear
                    .frame(width: axis == .vertical ? 7 : nil, height: axis == .horizontal ? 7 : nil)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside {
                            (axis == .vertical ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let origin = start ?? width
                            start = origin
                            let delta = axis == .vertical ? drag.translation.width : drag.translation.height
                            width = min(range.upperBound, max(range.lowerBound, origin + delta))
                        }
                        .onEnded { _ in start = nil })
            }
            .zIndex(1)
            .accessibilityHidden(true)
    }
}
