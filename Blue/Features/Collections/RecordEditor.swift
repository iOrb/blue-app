import SwiftUI

struct RecordEditor: View {
    var recordID: UUID?
    var collectionID: UUID?
    @Environment(LibraryStore.self) private var store
    @Environment(NavigationState.self) private var navigation
    @Environment(\.blueSheetSurface) private var sheetSurface
    @Environment(Localizer.self) private var l
    @Environment(\.dismiss) private var dismiss
    @Environment(\.blueSheetDismiss) private var sheetDismiss
    @State private var draft: Record?
    @State private var initial: Record?
    @State private var title = ""
    @State private var markdown = ""
    @State private var error: String?
    @State private var interacted = false
    @State private var artwork: (source: WebSource, image: CGImage)?
    private var artworkSources: [WebSource] {
        Array((draft?.sources ?? []).filter { !$0.artworkURLs.isEmpty }.prefix(4))
    }

    var body: some View {
        VStack(spacing: 0) {
            BlueSheetHeader(title: "", close: close) {
                if hasChanges {
                    BlueDoneButton {
                        if error != nil { save() }
                        if error == nil { close() }
                    }.accessibilityIdentifier("finishRecord")
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let artwork, let credit = artwork.source.imageCreditURL {
                        Link(destination: credit) {
                            Canvas { context, size in
                                let image = artwork.image
                                let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
                                let width = CGFloat(image.width) * scale
                                let height = CGFloat(image.height) * scale
                                let crop = CGRect(
                                    x: (size.width - width) / 2, y: (size.height - height) / 2, width: width,
                                    height: height)
                                context.draw(Image(decorative: image, scale: 1), in: crop)
                            }.aspectRatio(1.55, contentMode: .fit).contentShape(Rectangle()).mask {
                                LinearGradient(
                                    stops: [
                                        .init(color: .black, location: 0.78), .init(color: .clear, location: 1),
                                    ], startPoint: .top, endPoint: .bottom)
                            }
                        }.buttonStyle(.plain).accessibilityLabel(artwork.source.title)
                            .accessibilityIdentifier("recordArtwork")
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(
                            l("title"),
                            text: Binding(
                                get: { title },
                                set: {
                                    title = $0
                                    save()
                                }), axis: .vertical
                        )
                        .font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .padding(.top, artwork == nil ? 14 : 0)
                        .accessibilityIdentifier("recordTitle")
                        if let draft, let collection = store.collection(draft.collectionID) {
                            let markers =
                                [collection.fields.first { $0.kind == .favorite } ?? .favoriteIndicator]
                                + collection.fields.filter {
                                    $0.kind != .favorite
                                        && ($0.kind.isBoolean || $0.kind == .status || $0.kind == .rating)
                                }
                            let primary = collection.quickFields()
                            let additional = markers.filter { marker in !primary.contains { $0.id == marker.id } }
                            PropertyFlow(centered: true, spacing: 12) {
                                ForEach(primary) { field in property(field, record: draft, prominent: true) }
                            }
                            .padding(.top, 4).padding(.bottom, additional.isEmpty ? 8 : 0)
                            if !additional.isEmpty {
                                PropertyFlow(centered: true, spacing: 8) {
                                    ForEach(additional) { field in property(field, record: draft) }
                                }.padding(.bottom, 8)
                            }
                            PlainNoteBody(
                                text: Binding(
                                    get: { markdown },
                                    set: {
                                        markdown = $0
                                        save()
                                    }), identifier: "recordBody", minimumLines: 2, fullAddresses: true)
                            ForEach(
                                collection.fields.filter {
                                    $0.isLinkText && draft.values[$0.id]?.text?.isEmpty == false
                                }
                            ) { field in
                                property(field, record: draft, asField: true)
                            }
                            let noteLines = collection.fields.compactMap { field -> String? in
                                guard !field.isLinkText, !markers.contains(where: { $0.id == field.id }),
                                    let value = draft.values[field.id]
                                else { return nil }
                                let text = l.value(value, field: field)
                                return text.isEmpty ? nil : l.text(field.label) + " · " + text
                            }
                            if !noteLines.isEmpty {
                                Text(
                                    SavedWebLink.attributedText(noteLines.joined(separator: "\n"), fullAddresses: true)
                                ).font(.footnote)
                                    .foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            ForEach(extraSources(draft, collection: collection), id: \.url) { source in
                                WebLinkRow(link: SavedWebLink(url: source.url, name: source.title))
                            }
                        }
                        ErrorLine(key: error)
                    }.padding(.horizontal, 18).padding(.vertical, 10)
                }.frame(
                    maxWidth: 760, alignment: .leading
                ).frame(maxWidth: .infinity).blueSheetContentSize()
            }.accessibilityIdentifier("recordEditor").scrollDismissesKeyboard(.interactively)
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { interacted = true }
                }
        }.background(sheetSurface).modifier(KeyboardDismissToolbar())
            .onAppear {
                guard draft == nil else { return }
                if let recordID {
                    draft = store.record(recordID)
                } else if let collectionID {
                    draft = navigation.unnamedRecords[collectionID] ?? Record(collectionID: collectionID, title: "")
                }
                title = draft?.title ?? ""
                markdown = draft.map { l.text($0.markdown) } ?? ""
                initial = draft
            }
            .task(id: artworkSources) {
                let sources = artworkSources
                if let artwork, sources.contains(artwork.source) { return }
                artwork = nil
                for source in sources {
                    guard !Task.isCancelled else { return }
                    if let image = await RecordArtworkLoader.shared.image(for: source), !Task.isCancelled, !interacted {
                        artwork = (source, image)
                        return
                    }
                }
            }
            .onDisappear {
                if let draft, let stored = store.record(draft.id), draft.revision == stored.revision,
                    let collection = store.collection(draft.collectionID),
                    SavedWebLink.migratingTitle(of: stored, fields: collection.fields) != stored
                {
                    do { try store.saveRecord(stored, expectedRevision: stored.revision) } catch {
                        navigation.noticeKey = (error as? BlueError ?? .saveFailed).key
                    }
                }
                guard var draft, collectionID != nil, store.record(draft.id) == nil else { return }
                draft.markdown = .user(markdown)
                let hasContent = !markdown.isEmpty || !draft.values.isEmpty || draft.isFavorite
                navigation.unnamedRecords[draft.collectionID] = hasContent ? draft : nil
            }
            .onChange(of: l.language) { _, _ in if let draft { markdown = l.text(draft.markdown) } }
            .onChange(of: draft.flatMap { store.record($0.id)?.revision }) { _, _ in
                guard error == nil, let id = draft?.id, let fresh = store.record(id) else { return }
                draft = fresh
                title = fresh.title
                markdown = l.text(fresh.markdown)
            }
    }

    private func extraSources(_ record: Record, collection: Collection) -> [WebSource] {
        let linkedFields = collection.fields.filter(\.isLinkText).compactMap { record.values[$0.id]?.text }
        var seen = Set(([markdown] + linkedFields).flatMap { SavedWebLink.matches(in: $0).map { $0.link.url } })
        return (record.sources ?? []).filter { seen.insert($0.url).inserted }
    }

    private var hasChanges: Bool {
        guard let initial, let draft, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return title != initial.title || markdown != l.text(initial.markdown)
            || draft.values != initial.values || draft.isFavorite != initial.isFavorite
    }
    private func close() {
        if let sheetDismiss { sheetDismiss() } else { dismiss() }
    }

    private func property(
        _ field: FieldDefinition, record: Record, asField: Bool = false, prominent: Bool = false
    ) -> some View {
        PropertyControl(
            field: field, value: field.kind == .favorite ? .flag(record.isFavorite) : record.values[field.id],
            asField: asField, prominent: prominent
        ) { value in
            guard var updated = draft else { return }
            var nextValue = value
            if initial?.values[field.id] == nil {
                if field.kind.isBoolean && value?.flag == false
                    || field.kind == .status && value?.text == field.inactiveStatus
                {
                    nextValue = nil
                }
            }
            if field.kind == .favorite { updated.favorite = value?.flag ?? false }
            if field.id != "__favorite" { updated.values[field.id] = nextValue }
            draft = updated
            save()
        }
    }

    private func save() {
        interacted = true
        guard var next = draft, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        next.title = title
        if markdown != l.text(next.markdown) { next.markdown = .user(markdown) }
        do {
            try store.saveRecord(
                next, expectedRevision: store.record(next.id) == nil ? nil : next.revision, editingName: true)
            draft = store.record(next.id)
            if collectionID != nil { navigation.unnamedRecords.removeValue(forKey: next.collectionID) }
            error = nil
        } catch { self.error = (error as? BlueError ?? .saveFailed).key }
    }
}
