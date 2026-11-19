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
    @State private var addedFields: Set<String> = []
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
                VStack(alignment: .leading, spacing: 16) {
                    if let artwork, let credit = artwork.source.imageCreditURL {
                        let image = artwork.image
                        Link(destination: credit) {
                            Image(decorative: image, scale: 1)
                                .resizable().aspectRatio(contentMode: .fit)
                                .frame(maxWidth: min(360, 248 * CGFloat(image.width) / CGFloat(image.height)))
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .mask {
                                    LinearGradient(
                                        stops: [
                                            .init(color: .black, location: 0.0), .init(color: .black, location: 0.76),
                                            .init(color: .black.opacity(0.8), location: 0.87),
                                            .init(color: .clear, location: 1),
                                        ], startPoint: .top, endPoint: .bottom)
                                }
                        }.buttonStyle(.plain).accessibilityLabel(artwork.source.title)
                            .accessibilityIdentifier("recordArtwork")
                            .frame(maxWidth: .infinity)
                    }
                    TextField(
                        l("title"),
                        text: Binding(
                            get: { title },
                            set: {
                                title = $0
                                save()
                            }), axis: .vertical
                    )
                    .font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("recordTitle")
                    if let draft, let collection = store.collection(draft.collectionID) {
                        let markers = collection.quickFields().filter { $0.kind != .rating }
                        HStack(spacing: 4) {
                            ForEach(markers) { field in property(field, record: draft) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        let fields = collection.fields.filter { field in !markers.contains { $0.id == field.id } }
                        let visible = fields.filter {
                            draft.values[$0.id] != nil || $0.kind == .rating || addedFields.contains($0.id)
                                || $0.isLinkText
                        }
                        let other = fields.filter { field in !visible.contains { $0.id == field.id } }
                        PlainNoteBody(
                            text: Binding(
                                get: { markdown },
                                set: {
                                    markdown = $0
                                    save()
                                }), identifier: "recordBody", minimumLines: 2)
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(visible) { field in property(field, record: draft, asField: true) }
                            if !other.isEmpty {
                                Menu {
                                    ForEach(other) { field in
                                        Button(l.text(field.label)) { addedFields.insert(field.id) }
                                    }
                                } label: {
                                    Label(l("record.addDetail"), systemImage: "plus.circle").font(.subheadline)
                                        .frame(minHeight: 44)
                                }.accessibilityIdentifier("addRecordDetail")
                            }
                        }
                        if let sources = draft.sources, !sources.isEmpty {
                            DisclosureGroup(l("record.sources")) {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(sources, id: \.url) { source in
                                        VStack(alignment: .leading, spacing: 4) {
                                            WebLinkRow(link: SavedWebLink(url: source.url, name: source.title))
                                            if !source.summary.isEmpty {
                                                Text(source.summary).font(.footnote).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                            }.font(.subheadline)
                        }
                    }
                    ErrorLine(key: error)
                }.padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 16).frame(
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

    private func property(_ field: FieldDefinition, record: Record, asField: Bool = false) -> some View {
        PropertyControl(
            field: field, value: field.kind == .favorite ? .flag(record.isFavorite) : record.values[field.id],
            asField: asField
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
