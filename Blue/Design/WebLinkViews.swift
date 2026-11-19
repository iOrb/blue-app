import SwiftUI

struct WebLinkRow: View {
    let link: SavedWebLink
    var body: some View {
        Link(destination: link.url) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let name = link.name, !name.isEmpty, name != link.url.absoluteString {
                        Text(verbatim: name).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    }
                    Text(verbatim: link.url.absoluteString).font(.subheadline).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.caption).accessibilityHidden(true)
            }.foregroundStyle(Color(uiColor: .link)).frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityLabel(link.url.absoluteString).accessibilityHint(link.name ?? link.host)
    }
}

/// Keep a note editable as plain text while making its addresses directly actionable at rest.
struct ReadableLinkText<Editor: View>: View {
    let text: String
    var fullAddresses = false
    let isFocused: Bool
    let focus: () -> Void
    @ViewBuilder let editor: () -> Editor
    @State private var editing = false
    @Environment(Localizer.self) private var l

    var body: some View {
        let hits = SavedWebLink.matches(in: text)
        if isFocused || editing || hits.isEmpty {
            editor()
                .onAppear { if editing { focus() } }
                .onChange(of: isFocused) { _, active in if !active { editing = false } }
        } else {
            HStack(alignment: .top, spacing: 6) {
                Text(SavedWebLink.attributedText(text, hits: hits, editURL: Self.editURL, fullAddresses: fullAddresses))
                    .frame(
                        maxWidth: .infinity, alignment: .leading
                    )
                    .environment(
                        \.openURL,
                        OpenURLAction { url in
                            if url == Self.editURL {
                                editing = true
                                return .handled
                            }
                            return .systemAction
                        })
                Button {
                    editing = true
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Circle())
                }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(l("edit")).accessibilityIdentifier(
                    "editLinkedText")
            }
        }
    }

    private static var editURL: URL { URL(string: "blue-editor:edit")! }

}

extension SavedWebLink {
    static func attributedText(_ text: String, hits: [Match]? = nil, editURL: URL? = nil, fullAddresses: Bool = false)
        -> AttributedString
    {
        var result = AttributedString()
        var start = text.startIndex
        func appendProse(_ part: Substring) {
            var prose = AttributedString(String(part))
            prose.link = editURL
            prose.foregroundColor = .primary
            prose.underlineStyle = .none
            result += prose
        }
        for hit in hits ?? matches(in: text) where hit.range.lowerBound >= start {
            appendProse(text[start..<hit.range.lowerBound])
            var label = AttributedString((fullAddresses ? hit.link.line : hit.link.label) + " ↗")
            label.foregroundColor = Color(uiColor: .link)
            label.link = hit.link.url
            result += label
            start = hit.range.upperBound
        }
        appendProse(text[start...])
        return result
    }
}

struct NamedLinkField: View {
    let field: FieldDefinition
    let text: String
    let save: (FieldValue?) -> Void
    @Environment(Localizer.self) private var l
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(text.components(separatedBy: .newlines).enumerated()), id: \.offset) { index, line in
                if let link = SavedWebLink.line(line) {
                    WebLinkRow(link: link).accessibilityIdentifier("open-\(field.id)-\(index)")
                } else if !line.isEmpty {
                    Text(SavedWebLink.attributedText(line, fullAddresses: true)).font(.subheadline)
                }
            }
        }
        .contextMenu { Button(l("links.edit"), systemImage: "link") { editing = true } }
        .accessibilityAction(named: l("links.edit")) { editing = true }
        .blueSheet(isPresented: $editing, title: l.text(field.label), initialHeight: 300, ownHeader: true) {
            LinkTextEditor(original: text, save: save, close: { editing = false })
        }
    }
}

private struct LinkTextEditor: View {
    private struct Entry: Identifiable {
        let id = UUID()
        var name = ""
        var address = ""
        var unparsed: String?
        let originalLine: String

        init(_ line: String = "") {
            originalLine = line
            if let link = SavedWebLink.line(line) {
                name = link.name ?? ""
                address = link.url.absoluteString
            } else if !line.isEmpty {
                unparsed = line
            }
        }
        var encoded: String? {
            if let unparsed { return unparsed }
            if let original = SavedWebLink.line(originalLine), name == original.name ?? "",
                address == original.url.absoluteString
            {
                return originalLine
            }
            let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if label.isEmpty && address.isEmpty { return "" }
            guard let url = SavedWebLink.address(address), !label.contains(where: \.isNewline) else { return nil }
            return SavedWebLink(url: url, name: label).line
        }
    }

    let original: String
    let save: (FieldValue?) -> Void
    let close: () -> Void
    @Environment(Localizer.self) private var l
    @State private var entries: [Entry]
    @State private var initial: String
    @State private var deleting: UUID?
    @State private var confirmDelete = false

    init(original: String, save: @escaping (FieldValue?) -> Void, close: @escaping () -> Void) {
        self.original = original
        self.save = save
        self.close = close
        _initial = State(initialValue: original)
        _entries = State(initialValue: original.components(separatedBy: .newlines).map { Entry($0) })
    }

    private var encoded: String? {
        let lines = entries.compactMap(\.encoded)
        guard lines.count == entries.count else { return nil }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            BlueSheetHeader(title: l("links.title"), close: close) {
                if let encoded, encoded != initial, encoded.count <= 10_000, original == initial {
                    BlueDoneButton {
                        save(encoded.isEmpty ? nil : .text(encoded))
                        close()
                    }.accessibilityIdentifier("saveLinks")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach($entries) { $entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                if entry.unparsed != nil {
                                    TextField(
                                        l("field.text"),
                                        text: Binding(get: { entry.unparsed ?? "" }, set: { entry.unparsed = $0 }),
                                        axis: .vertical)
                                } else {
                                    TextField(l("links.name"), text: $entry.name)
                                        .accessibilityIdentifier("linkName")
                                    TextField(l("links.address"), text: $entry.address, axis: .vertical)
                                        .font(.subheadline).foregroundStyle(.secondary).keyboardType(.URL)
                                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                                        .accessibilityLabel(l("links.address")).accessibilityIdentifier("linkAddress")
                                }
                            }
                            Button(role: .destructive) {
                                deleting = entry.id
                                confirmDelete = true
                            } label: {
                                Image(systemName: "trash").frame(width: 44, height: 44)
                            }.accessibilityLabel(l("delete"))
                        }.padding(.vertical, 4)
                    }
                    Button {
                        entries.append(Entry())
                    } label: {
                        Label(l("links.add"), systemImage: "plus").frame(minHeight: 44)
                    }.accessibilityIdentifier("addLink")
                    if original != initial { ErrorLine(key: BlueError.staleRevision.key) }
                }.padding(.horizontal, 20).blueSheetContentSize()
            }.scrollDismissesKeyboard(.interactively)
        }.blueConfirmation(
            isPresented: $confirmDelete,
            title: l("delete.confirm")
        ) {
            if let deleting { entries.removeAll { $0.id == deleting } }
        }
    }
}
