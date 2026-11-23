import SwiftUI

/// A compact, readable action shared by navigation, filters and item properties.
struct QuickChoice: View {
    let title: String
    let symbol: String
    var selected = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 13).frame(minHeight: 44)
                .foregroundStyle(selected ? Color(uiColor: .systemBackground) : Color.primary)
                .background(selected ? Color.primary : Color.primary.opacity(0.055), in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ItemGlyph: View {
    let symbol: String
    var body: some View {
        if UIImage(systemName: symbol) != nil {
            Image(systemName: symbol)
        } else if symbol.count == 1, symbol.unicodeScalars.contains(where: { $0.properties.isEmoji }) {
            Text(symbol)
        } else {
            Image(systemName: "circle")
        }
    }
}

extension IndicatorTint {
    var color: Color {
        switch self {
        case .blue: .blue
        case .purple: .purple
        case .orange: .orange
        case .green: .green
        case .red: .red
        case .pink: .pink
        case .yellow: .yellow
        }
    }
}

extension FieldDefinition {
    static var favoriteIndicator: FieldDefinition {
        FieldDefinition(
            id: "__favorite", label: .key("field.favorite"), kind: .favorite, showInRow: true, tint: .yellow)
    }
    var indicatorSymbol: String { icon ?? kind.symbol }
    var indicatorColor: Color { (tint ?? (kind == .favorite ? .yellow : kind == .like ? .pink : .blue)).color }
}

extension Collection {
    func quickFields(includeFavorite: Bool = true) -> [FieldDefinition] {
        let favorite = fields.first { $0.kind == .favorite } ?? .favoriteIndicator
        let available = fields.filter {
            $0.kind != .favorite && $0.showInRow && ($0.kind.isBoolean || $0.kind == .status || $0.kind == .rating)
        }
        return Array(((includeFavorite ? [favorite] : []) + available).prefix(3))
    }
}

private struct IndicatorDeformation {
    var width = 1.0
    var height = 1.0
    var angle = 0.0
    var rise = 0.0
    var anchor = UnitPoint.center

    init(symbol: String, progress: Double) {
        // Compress quickly, ease into the overshoot, then accelerate back before a small rebound.
        let squeeze: Double
        let rebound: Double
        switch progress {
        case ..<0.14:
            squeeze = 1 - pow(1 - progress / 0.14, 3)
            rebound = 0
        case ..<0.38:
            let advance = (progress - 0.14) / 0.24
            squeeze = pow(1 - advance, 3)
            rebound = 1 - pow(1 - advance, 3)
        case ..<0.81:
            let retreat = (progress - 0.38) / 0.43
            squeeze = 0
            rebound = 1 - 1.10 * retreat * retreat
        default:
            let settle = (progress - 0.81) / 0.19
            squeeze = 0
            rebound = -0.10 * pow(1 - settle, 2)
        }
        switch symbol.split(separator: ".").first {
        case "eye":
            width += 0.09 * squeeze - 0.04 * rebound
            height += -0.52 * squeeze + 0.19 * rebound
        case "heart":
            width += 0.15 * squeeze + 0.10 * rebound
            height += -0.24 * squeeze + 0.27 * rebound
            rise = 0.07 * rebound
            anchor = .bottom
        case "star", "sparkles":
            width += -0.10 * squeeze + 0.23 * rebound
            height += -0.16 * squeeze + 0.11 * rebound
            angle = -5 * squeeze + 10 * rebound
        case "hand", "checkmark", "flag", "mappin":
            width += 0.05 * squeeze + 0.06 * rebound
            height += -0.19 * squeeze + 0.17 * rebound
            angle = 6 * squeeze - 13 * rebound
            anchor = .bottomLeading
        default:
            width += 0.10 * squeeze + 0.05 * rebound
            height += -0.20 * squeeze + 0.22 * rebound
            rise = 0.11 * rebound
        }
    }
}

private struct IndicatorFace: View {
    let symbol: String
    let tint: Color
    let selected: Bool
    let compact: Bool
    let prominent: Bool
    let activation: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let size: CGFloat = compact ? 19 : prominent ? 37 : 26
        let target: CGFloat = prominent ? 66 : 44
        let glyph = ItemGlyph(symbol: symbol)
            .symbolVariant(selected ? .fill : .none)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(selected ? tint : Color(uiColor: .tertiaryLabel))
            .saturation(selected ? 1 : 0)
        Group {
            if compact || reduceMotion {
                glyph
            } else {
                glyph.modifier(
                    ReactionMotion(symbol: symbol, size: size, trigger: activation, tint: tint, selected: selected))
            }
        }
        .frame(width: compact ? 25 : target, height: compact ? 26 : target)
        .contentShape(Circle())
    }
}

private struct ReactionMotion: ViewModifier {
    let symbol: String
    let size: CGFloat
    let trigger: Int
    let tint: Color
    let selected: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 1.0, trigger: trigger) { icon, progress in
            let shape = IndicatorDeformation(symbol: symbol, progress: selected ? progress : 1)
            icon.scaleEffect(x: shape.width, y: shape.height, anchor: shape.anchor)
                .rotationEffect(.degrees(shape.angle), anchor: shape.anchor)
                .offset(y: -size * shape.rise)
                .background {
                    if selected, progress > 0.18, progress < 0.72 {
                        let trail = (progress - 0.18) / 0.54
                        Canvas { context, bounds in
                            let distance = size * (0.38 + 0.41 * (1 - pow(1 - trail, 2)))
                            let fade = min(1, trail * 7) * pow(1 - trail, 2)
                            for index in 0..<6 {
                                let angle = Double(index) * .pi / 3 - 0.30
                                let center = CGPoint(
                                    x: bounds.width / 2 + cos(angle) * distance,
                                    y: bounds.height / 2 + sin(angle) * distance
                                )
                                let radius = (index.isMultiple(of: 2) ? 1.7 : 1.2) * (1 - 0.4 * trail)
                                context.fill(
                                    Path(
                                        ellipseIn: CGRect(
                                            x: center.x - radius, y: center.y - radius, width: radius * 2,
                                            height: radius * 2)),
                                    with: .color(tint.opacity(0.72 * fade)))
                            }
                        }
                        .frame(width: size * 2, height: size * 2)
                        .allowsHitTesting(false)
                    }
                }
        } keyframes: { _ in
            MoveKeyframe(0)
            LinearKeyframe(1, duration: 0.76)
        }
    }
}

private struct MarkerPress: ButtonStyle {
    let row: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background {
            if configuration.isPressed {
                if row {
                    RoundedRectangle(cornerRadius: 9).fill(.primary.opacity(0.07))
                } else {
                    Circle().fill(.primary.opacity(0.09))
                }
            }
        }
    }
}

extension FieldDefinition {
    /// Compatibility for saved starter schemas. New schemas carry their own display metadata.
    var inactiveStatus: String? {
        inactiveOptionID
            ?? options.first { ["wantWatch", "wantPlay", "wantTry", "wantVisit", "wantExplore"].contains($0.id) }?.id
    }
    func symbol(for option: FieldOption) -> String {
        if let icon = option.icon { return icon }
        switch option.id {
        case "watched": return "eye"
        case "watching", "playing": return "play"
        case "finished", "tried": return "checkmark.circle"
        case "visited": return "mappin"
        case "exploring": return "music.note"
        default: return indicatorSymbol
        }
    }
    var numberOptions: [Double] {
        let lower = minimum ?? 0
        let upper = maximum ?? max(lower, kind == .rating ? 10 : 100)
        let increment = step ?? (kind == .rating ? 0.5 : 1)
        guard lower.isFinite, upper.isFinite, increment > 0, upper >= lower else { return [] }
        return (0...min(1000, Int((upper - lower) / increment))).map { lower + Double($0) * increment }
    }
}

private struct PropertyPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.62 : 1)
    }
}

struct PropertyControl: View {
    let field: FieldDefinition
    let value: FieldValue?
    var filter = false
    var asField = false
    var compact = false
    var readOnly = false
    var prominent = false
    var save: (FieldValue?) -> Void
    @Environment(Localizer.self) private var l
    @State private var activation = 0
    @State private var showing = false
    @FocusState private var textFocused: Bool
    private func focusText() { textFocused = true }
    private var target: CGFloat { prominent ? 66 : 44 }

    var body: some View {
        if field.kind.isBoolean || field.kind == .status || readOnly || (asField && field.kind == .text) {
            control
        } else {
            control.blueSheet(isPresented: $showing, title: l.text(field.label), initialHeight: 280) { editor }
        }
    }

    @ViewBuilder private var control: some View {
        if field.kind.isBoolean {
            let selected = value?.flag == true
            Button {
                if !selected { activation += 1 }
                save(.flag(!selected))
            } label: {
                face(symbol: field.indicatorSymbol, selected: selected)
            }.buttonStyle(MarkerPress(row: asField)).accessibilityLabel(l.text(field.label)).accessibilityValue(
                l(selected ? "yes" : "no")
            )
            .accessibilityAddTraits(selected ? .isSelected : [])
        } else if field.kind == .status {
            let options = field.options.filter { $0.id != field.inactiveStatus }
            let current = options.first { $0.id == value?.text }
            let displayed = current ?? options.first
            if let displayed {
                let label = l.text(displayed.label)
                if options.count == 1 || readOnly {
                    Button {
                        if current == nil { activation += 1 }
                        save(current != nil ? inactiveValue : .option(displayed.id))
                    } label: {
                        face(symbol: field.symbol(for: displayed), selected: current != nil)
                    }.buttonStyle(MarkerPress(row: asField)).accessibilityLabel(label).accessibilityValue(
                        l(current != nil ? "yes" : "no")
                    )
                    .accessibilityAddTraits(current == nil ? [] : .isSelected)
                    .accessibilityIdentifier("option-\(field.id)-\(displayed.id)")
                } else {
                    Menu {
                        ForEach(options) { option in
                            Button {
                                if current?.id != option.id { activation += 1 }
                                save(current?.id == option.id ? inactiveValue : .option(option.id))
                            } label: {
                                if current?.id == option.id {
                                    Label(l.text(option.label), systemImage: "checkmark")
                                } else {
                                    Text(l.text(option.label))
                                }
                            }
                        }
                        if current != nil { Button(l("filters.clear")) { save(inactiveValue) } }
                    } label: {
                        face(symbol: field.symbol(for: displayed), selected: current != nil)
                    }.accessibilityLabel(l.text(field.label)).accessibilityValue(
                        current.map { l.text($0.label) } ?? l("value.empty"))
                }
            }
        } else if asField && field.isLinkText {
            NamedLinkField(field: field, text: value?.text ?? "", save: save)
        } else if asField && field.kind == .text {
            VStack(alignment: .leading, spacing: 3) {
                Text(l.text(field.label)).font(.caption).foregroundStyle(.secondary)
                ReadableLinkText(text: value?.text ?? "", isFocused: textFocused, focus: focusText) {
                    TextField(
                        "",
                        text: Binding(
                            get: { value?.text ?? "" },
                            set: { save($0.isEmpty ? nil : .text($0)) }), axis: .vertical
                    )
                    .font(.body).lineLimit(1...8).textFieldStyle(.plain)
                    .focused($textFocused)
                    .accessibilityLabel(l.text(field.label))
                    .accessibilityIdentifier("property-\(field.id)")
                }
            }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        } else {
            Button {
                showing = true
            } label: {
                if asField {
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(l.text(field.label)).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(value == nil ? "·" : l.value(value, field: field))
                            .multilineTextAlignment(.trailing).monospacedDigit()
                    }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                } else if let number = value?.number {
                    let lower = field.minimum ?? 0
                    let fraction = min(1, max(0, (number - lower) / max(1, (field.maximum ?? 10) - lower)))
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.28), lineWidth: 2)
                        Circle().trim(from: 0, to: fraction).stroke(
                            field.indicatorColor,
                            style: StrokeStyle(lineWidth: 2, lineCap: .round)
                        ).rotationEffect(.degrees(-90))
                        if !compact {
                            Text(l.number(number)).font((prominent ? Font.subheadline : .caption2).weight(.semibold))
                                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 3)
                        }
                    }.frame(width: compact ? 17 : prominent ? 43 : 31, height: compact ? 17 : prominent ? 43 : 31)
                        .frame(width: compact ? 25 : target, height: compact ? 26 : target)
                        .contentShape(Circle())
                } else {
                    Circle().fill(.secondary).frame(width: prominent ? 5 : 3, height: prominent ? 5 : 3)
                        .frame(width: compact ? 25 : target, height: compact ? 26 : target)
                        .contentShape(Circle())
                }
            }.buttonStyle(PropertyPress()).accessibilityLabel(l.text(field.label))
                .accessibilityValue(l.value(value, field: field)).accessibilityIdentifier("property-\(field.id)")
        }
    }

    private var inactiveValue: FieldValue? { filter ? nil : field.inactiveStatus.map(FieldValue.option) }

    @ViewBuilder private func face(symbol: String, selected: Bool) -> some View {
        if asField {
            HStack {
                Text(l.text(field.label)).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                IndicatorFace(
                    symbol: symbol, tint: field.indicatorColor, selected: selected, compact: false, prominent: false,
                    activation: activation)
            }.frame(minHeight: 44).contentShape(Rectangle())
        } else {
            IndicatorFace(
                symbol: symbol, tint: field.indicatorColor, selected: selected, compact: compact,
                prominent: prominent, activation: activation
            )
        }
    }

    private var editor: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if field.kind == .rating || field.kind == .number {
                    Picker(
                        l.text(field.label),
                        selection: Binding(get: { value?.number ?? field.minimum ?? 0 }, set: { save(.number($0)) })
                    ) {
                        ForEach(field.numberOptions, id: \.self) { number in Text(l.number(number)).tag(number) }
                    }.pickerStyle(.wheel).labelsHidden().frame(height: 160).clipped()
                        .accessibilityIdentifier("numberWheel")
                } else if field.kind == .date {
                    DatePicker(
                        l.text(field.label),
                        selection: Binding(
                            get: {
                                if case .date(let date) = value { return date }
                                return Date()
                            }, set: { save(.date($0)) }), displayedComponents: .date
                    ).datePickerStyle(.graphical)
                } else {
                    TextField(
                        l.text(field.label),
                        text: Binding(
                            get: { value?.text ?? "" },
                            set: { text in
                                save(
                                    text.isEmpty
                                        ? nil
                                        : field.kind == .tags
                                            ? .tags(
                                                text.split(separator: ",").map {
                                                    $0.trimmingCharacters(in: .whitespaces)
                                                }) : .text(text))
                            }), axis: .vertical
                    ).lineLimit(3...12)
                }
                if value != nil {
                    Button(l("filters.clear")) {
                        save(nil)
                        showing = false
                    }.frame(minHeight: 44)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.bottom, 12)
            .blueSheetContentSize()
        }.scrollDismissesKeyboard(.interactively)
    }
}

struct RecordIndicators: View {
    let record: Record
    let collection: Collection
    var interactive = false
    var includeFavorite = true
    var includeEmptyFields = false
    var compact = false
    @Environment(LibraryStore.self) private var store
    @Environment(NavigationState.self) private var navigation
    var body: some View {
        let markers = collection.quickFields(includeFavorite: includeFavorite).filter { compact || $0.kind != .rating }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: compact ? 3 : 4) {
                ForEach(markers) { field in property(field) }
            }
            if !compact {
                ForEach(
                    collection.fields.filter { field in
                        (field.kind != .favorite || includeFavorite) && !markers.contains(where: { $0.id == field.id })
                            && (includeEmptyFields || record.values[field.id] != nil || field.kind == .rating
                                || field.kind.isBoolean)
                    }
                ) { field in property(field, asField: true) }
            }
        }
    }

    private func property(_ field: FieldDefinition, asField: Bool = false) -> some View {
        PropertyControl(
            field: field, value: field.kind == .favorite ? .flag(record.isFavorite) : record.values[field.id],
            asField: asField, compact: compact, readOnly: !interactive
        ) { value in
            guard interactive, var fresh = store.record(record.id) else { return }
            if field.kind == .favorite { fresh.favorite = value?.flag ?? false }
            if field.id != "__favorite" { fresh.values[field.id] = value }
            do { try store.saveRecord(fresh, expectedRevision: fresh.revision) } catch {
                navigation.noticeKey = (error as? BlueError ?? .saveFailed).key
            }
        }.disabled(!interactive)
    }
}

struct PropertyFlow: Layout {
    var centered = false
    var trailing = false
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += min(size.width, width) + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width, height: y + rowHeight)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var rows: [[Int]] = [[]]
        var widths: [CGFloat] = [0]
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        for index in sizes.indices {
            let width = min(sizes[index].width, bounds.width)
            if !rows[rows.count - 1].isEmpty && widths[widths.count - 1] + spacing + width > bounds.width {
                rows.append([])
                widths.append(0)
            }
            let row = rows.count - 1
            if !rows[row].isEmpty { widths[row] += spacing }
            rows[row].append(index)
            widths[row] += width
        }
        var y = bounds.minY
        for (rowIndex, row) in rows.enumerated() {
            let remaining = max(0, bounds.width - widths[rowIndex])
            var x = bounds.minX + (trailing ? remaining : centered ? remaining / 2 : 0)
            for index in row {
                let size = sizes[index]
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
            y += (row.map { sizes[$0].height }.max() ?? 0) + spacing
        }
    }
}
