import PhotosUI
import SwiftUI

@MainActor private enum ArtworkCache {
    static let images: NSCache<NSUUID, UIImage> = {
        let cache = NSCache<NSUUID, UIImage>()
        cache.totalCostLimit = 24_000_000
        return cache
    }()
    static func image(_ artwork: CollectionArtwork) -> UIImage? {
        if let image = images.object(forKey: artwork.id as NSUUID) { return image }
        guard let image = UIImage(data: artwork.jpeg) else { return nil }
        images.setObject(image, forKey: artwork.id as NSUUID, cost: Int(image.size.width * image.size.height * 4))
        return image
    }
}

struct CollectionArtworkView: View {
    let artwork: CollectionArtwork?
    var symbol = "list.bullet"
    var size: CGFloat = 52
    var fullWidth = false
    var body: some View {
        Rectangle().fill(.clear).aspectRatio(1, contentMode: .fit).overlay {
            if let artwork, let image = ArtworkCache.image(artwork) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ItemGlyph(symbol: symbol).font(.system(size: min(size * 0.55, 42))).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: fullWidth ? nil : size, height: fullWidth ? nil : size)
        .clipShape(RoundedRectangle(cornerRadius: fullWidth ? 0 : size * 0.16))
        .accessibilityHidden(true)
    }
}

struct CollectionArtworkEditor: View {
    let collectionID: UUID
    @Environment(LibraryStore.self) private var store
    @Environment(Localizer.self) private var l
    @Environment(NavigationState.self) private var navigation
    @Environment(\.blueSheetDismiss) private var closeSheet
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var thumbnailSize = 52
    @State private var symbol = "list.bullet"
    @State private var artwork: CollectionArtwork?
    @State private var originalSymbol = "list.bullet"
    @State private var originalArtwork: CollectionArtwork?
    @State private var mode = 0
    @State private var theme: CoverTheme?
    @State private var prompt = CoverPrompt(subject: "", atmosphere: "dusk")
    @State private var renderedPrompt: CoverPrompt?
    @State private var stagedTheme: CoverTheme?
    @State private var choices: CoverChoices?
    @State private var candidates: [CollectionArtwork] = []
    @State private var customSubject = false
    @FocusState private var enteringSubject: Bool
    @State private var photo: PhotosPickerItem?
    @State private var hasImageKey = false
    @State private var generating = false
    @State private var error: String?
    @State private var generation: Task<Void, Never>?
    private let symbols = [
        "list.bullet", "film", "book", "fork.knife", "music.note", "airplane", "mountain.2", "sparkles", "heart",
        "star", "house", "leaf", "🗿", "🍿", "🎮", "☕️",
    ]
    private var changed: Bool { symbol != originalSymbol || artwork != originalArtwork }

    var body: some View {
        VStack(spacing: 0) {
            BlueSheetHeader(title: l("artwork.title"), close: close) {
                if changed && !generating && (mode != 2 || (theme != nil && theme == stagedTheme)) {
                    BlueDoneButton(action: save).accessibilityIdentifier("saveCollectionArtwork")
                }
            }
            ScrollView {
                VStack(spacing: 20) {
                    Picker(l("artwork.title"), selection: $mode) {
                        Text(l("artwork.icon")).tag(0)
                        Text(l("artwork.photo")).tag(1)
                        Text(l("artwork.ai")).tag(2)
                    }.pickerStyle(.segmented).accessibilityIdentifier("artworkMode")
                    if mode != 2 {
                        CollectionArtworkView(
                            artwork: artwork, symbol: symbol, size: mode == 0 ? 96 : 160
                        )
                        .accessibilityIdentifier("artworkPreview")
                    }
                    if mode == 0 {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(48)), count: 4), spacing: 8) {
                            ForEach(symbols, id: \.self) { value in
                                let selected = symbol == value && artwork == nil
                                Button {
                                    symbol = value
                                    artwork = nil
                                } label: {
                                    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    ItemGlyph(symbol: value)
                                        .symbolVariant(selected ? .fill : .none)
                                        .font(.system(size: 22, weight: .medium))
                                        .foregroundStyle(selected ? Color.blue : Color.primary)
                                        .frame(width: 48, height: 48)
                                        .background(
                                            selected ? Color.blue.opacity(0.14) : Color(uiColor: .tertiarySystemFill),
                                            in: shape
                                        )
                                        .overlay { if selected { shape.strokeBorder(Color.blue.opacity(0.5)) } }
                                        .contentShape(shape)
                                }.buttonStyle(.plain).accessibilityLabel(value)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                    .accessibilityIdentifier("collectionSymbol-\(value)")
                            }
                        }.frame(maxWidth: .infinity)
                        TextField(
                            l("artwork.customIcon"),
                            text: Binding(
                                get: { symbol },
                                set: {
                                    symbol = $0
                                    artwork = nil
                                })
                        )
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("collectionSymbolInput")
                    } else if mode == 1 {
                        let choosePhoto = l("artwork.choosePhoto")
                        PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .automatic) {
                            Label(choosePhoto, systemImage: "photo.on.rectangle")
                                .frame(maxWidth: .infinity, minHeight: 48)
                        }.buttonStyle(BlueRowPress())
                    } else {
                        if let theme {
                            coverStudio(theme)
                        } else {
                            themeGallery
                        }
                    }
                    ErrorLine(key: error)
                }.frame(maxWidth: 480).padding(.horizontal, 20).padding(.bottom, 20)
                    .frame(maxWidth: .infinity)
            }.scrollDismissesKeyboard(.interactively)
        }
        .onAppear {
            hasImageKey = previewFixture || AssistantConnection.key(for: .openai) != nil
            guard let collection = store.collection(collectionID) else { return }
            symbol = collection.symbol
            artwork = collection.artwork
            originalSymbol = symbol
            originalArtwork = artwork
        }
        .onChange(of: mode) { _, value in
            if value != 1 { photo = nil }
            if value != 2 { generation?.cancel() }
            error = nil
        }
        .onDisappear { generation?.cancel() }
        .task(id: photo) {
            guard let photo else { return }
            do {
                guard let data = try await photo.loadTransferable(type: Data.self) else { throw BlueError.invalidValue }
                let next = try await Task.detached { try CollectionArtworkService.prepare(data) }.value
                try Task.checkCancellation()
                artwork = next
                error = nil
            } catch is CancellationError {} catch { self.error = "artwork.failed" }
        }
    }

    private var themeGallery: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l("artwork.themes")).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 12)], spacing: 12) {
                ForEach(CoverTheme.allCases) { theme in
                    Button {
                        self.theme = theme
                        prompt = CoverPrompt(subject: l(theme.subjects[0]), atmosphere: theme.atmosphere)
                        renderedPrompt = nil
                        candidates = []
                        choices = nil
                        customSubject = false
                    } label: {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay {
                                Image(theme.asset).resizable().scaledToFill().accessibilityHidden(true)
                            }
                            .overlay(alignment: .bottomLeading) {
                                Text(l(theme.title))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(12)
                                    .background(alignment: .bottom) {
                                        LinearGradient(
                                            colors: [.clear, .black.opacity(0.75)],
                                            startPoint: .top, endPoint: .bottom
                                        ).padding(.top, -22)
                                    }
                            }.clipShape(.rect(cornerRadius: 16))
                    }
                    .buttonStyle(BlueRowPress())
                    .accessibilityLabel(l(theme.title))
                    .accessibilityIdentifier("coverTheme-\(theme.rawValue)")
                }
            }
            if !hasImageKey { setupButton }
        }
    }

    private func coverStudio(_ theme: CoverTheme) -> some View {
        VStack(spacing: 12) {
            HStack(spacing: 4) {
                Button {
                    generation?.cancel()
                    self.theme = nil
                    error = nil
                } label: {
                    Image(systemName: "square.grid.2x2").frame(width: 44, height: 44)
                }.buttonStyle(.glass)
                    .accessibilityLabel(l("artwork.themes"))
                    .accessibilityIdentifier("coverThemes")
                Text(l(theme.title)).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let candidate = candidates.first(where: { $0.id == artwork?.id }) ?? candidates.first,
                        let image = ArtworkCache.image(candidate)
                    {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(theme.asset).resizable().scaledToFill()
                    }
                }
                .overlay {
                    if generating {
                        Color.black.opacity(0.25)
                        ProgressView().tint(.white)
                            .padding(14).background(.regularMaterial, in: Circle())
                            .accessibilityLabel(l("artwork.generating"))
                    }
                }
                .clipShape(.rect(cornerRadius: 18))
                .frame(maxWidth: 360)
                .accessibilityHidden(true)

            if !candidates.isEmpty {
                HStack(spacing: 10) {
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                        Button {
                            artwork = candidate
                        } label: {
                            CollectionArtworkView(artwork: candidate, size: min(thumbnailSize, 56))
                                .overlay {
                                    if artwork?.id == candidate.id {
                                        RoundedRectangle(cornerRadius: 10).strokeBorder(.blue, lineWidth: 2)
                                    }
                                }
                        }.buttonStyle(BlueRowPress())
                            .accessibilityLabel(l.format("artwork.variantNumber", index + 1))
                            .accessibilityAddTraits(artwork?.id == candidate.id ? .isSelected : [])
                            .accessibilityIdentifier("coverVariant-\(index + 1)")
                    }
                }.disabled(generating)
            }

            VStack(spacing: 6) {
                promptButton(prompt.subject, field: .subject, identifier: "artworkSubject")
                promptButton(
                    l("artwork.mood.\(prompt.atmosphere)"), field: .atmosphere, identifier: "coverAtmosphere")
            }.disabled(generating)

            if customSubject {
                TextField(l("artwork.subject"), text: $prompt.subject)
                    .textFieldStyle(.roundedBorder)
                    .focused($enteringSubject)
                    .onSubmit {
                        customSubject = false
                        choices = nil
                    }
                    .accessibilityIdentifier("customCoverSubject")
            } else if let choices {
                promptChoices(choices, theme: theme)
            }

            if hasImageKey {
                HStack(spacing: 10) {
                    Button {
                        randomize(theme)
                    } label: {
                        Image(systemName: "shuffle").frame(width: 44, height: 44)
                    }.buttonStyle(.glass)
                        .accessibilityLabel(l("artwork.shuffle"))
                        .accessibilityIdentifier("shuffleCover")
                    Button(action: generate) {
                        Label(
                            l(renderedPrompt == prompt ? "artwork.moreVariants" : "artwork.generate"),
                            systemImage: "sparkles"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.blue)
                    .accessibilityIdentifier("generateCover")
                    .disabled(!prompt.valid)
                }.disabled(generating)
                Text(l("artwork.privacy")).font(.caption).foregroundStyle(.secondary)
            } else {
                setupButton
            }
            if candidates.isEmpty {
                Button {
                    guard let data = UIImage(named: theme.asset)?.jpegData(compressionQuality: 0.9) else { return }
                    artwork = CollectionArtwork(jpeg: data)
                    stagedTheme = theme
                } label: {
                    Text(l("artwork.useTheme")).font(.footnote.weight(.medium)).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("useCoverTheme")
                .disabled(generating)
            }
        }
    }

    private var setupButton: some View {
        Button(l("artwork.setup")) {
            navigation.artworkRequestsSetup = true
            close()
        }.buttonStyle(.glass)
            .frame(minHeight: 44)
    }

    private func promptButton(_ value: String, field: CoverChoices, identifier: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                choices = choices == field ? nil : field
                customSubject = false
            }
        } label: {
            Text(value.isEmpty ? l("artwork.subject") : value)
                .font(.headline.weight(.semibold))
                .multilineTextAlignment(.center)
                .underline()
                .foregroundStyle(choices == field ? Color.blue : Color.primary)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(choices == field ? Color.blue.opacity(0.1) : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(BlueRowPress())
        .accessibilityLabel(l(field == .subject ? "artwork.subject" : "artwork.atmosphere"))
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier)
    }

    private func promptChoices(_ field: CoverChoices, theme: CoverTheme) -> some View {
        ViewThatFits(in: .horizontal) {
            choiceList(field, theme: theme).fixedSize(horizontal: true, vertical: false)
            ScrollView(.horizontal) { choiceList(field, theme: theme) }.scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity)
        .disabled(generating)
    }

    private func choiceList(_ field: CoverChoices, theme: CoverTheme) -> some View {
        HStack(spacing: 8) {
            if field == .subject {
                ForEach(theme.subjects, id: \.self) { key in
                    let value = l(key)
                    choiceButton(value, selected: prompt.subject == value, id: key) { prompt.subject = value }
                }
                choiceButton(l("artwork.customSubject"), selected: customSubject, id: "customCover") {
                    customSubject = true
                    enteringSubject = true
                }
            } else {
                ForEach(CoverTheme.atmospheres, id: \.self) { value in
                    choiceButton(l("artwork.mood.\(value)"), selected: prompt.atmosphere == value, id: value) {
                        prompt.atmosphere = value
                    }
                }
            }
        }
    }

    private func choiceButton(
        _ label: String, selected: Bool, id: String, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button {
            customSubject = false
            action()
        } label: {
            Text(label).font(.subheadline).fixedSize()
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(selected ? Color.blue.opacity(0.16) : Color.secondary.opacity(0.09), in: Capsule())
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("coverChoice-\(id)")
    }

    private func randomize(_ theme: CoverTheme) {
        let subjects = theme.subjects.map { l($0) }.filter { $0 != prompt.subject }
        let moods = CoverTheme.atmospheres.filter { $0 != prompt.atmosphere }
        guard let subject = subjects.randomElement(), let atmosphere = moods.randomElement() else { return }
        prompt = CoverPrompt(subject: subject, atmosphere: atmosphere)
        generate()
    }

    private func close() { if let closeSheet { closeSheet() } else { dismiss() } }
    private func save() {
        guard var collection = store.collection(collectionID) else { return }
        collection.symbol = symbol
        collection.artwork = artwork
        do {
            try store.saveCollection(collection)
            close()
        } catch { self.error = "artwork.failed" }
    }
    private var previewFixture: Bool {
        #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            return args.contains("--uitest") && args.contains("--test-cover-generation")
        #else
            return false
        #endif
    }

    private func generate() {
        guard !generating, prompt.valid, let theme else { return }
        let key = previewFixture ? nil : AssistantConnection.key(for: .openai)
        guard previewFixture || key != nil else { return }
        let requested = prompt
        let mood = l("artwork.mood.\(requested.atmosphere)")
        choices = nil
        customSubject = false
        enteringSubject = false
        generating = true
        error = nil
        generation = Task {
            defer { generating = false }
            do {
                let next: [CollectionArtwork]
                if let key {
                    next = try await CollectionArtworkService.generate(
                        prompt: requested.subject, atmosphere: mood, key: key)
                } else {
                    #if DEBUG
                        next = CoverTheme.allCases.filter { $0 != theme }.prefix(3).compactMap { fixture in
                            UIImage(named: fixture.asset)?.jpegData(compressionQuality: 0.8).map {
                                CollectionArtwork(jpeg: $0)
                            }
                        }
                    #else
                        throw BlueError.assistantNotConfigured
                    #endif
                }
                try Task.checkCancellation()
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
                    candidates = next
                    artwork = next.first
                    renderedPrompt = requested
                    stagedTheme = theme
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = (error as? BlueError)?.key ?? "artwork.failed"
            }
        }
    }
}

private enum CoverChoices {
    case subject, atmosphere
}

private struct CoverPrompt: Equatable {
    var subject: String
    var atmosphere: String
    var valid: Bool { subject.count <= 240 && !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

private enum CoverTheme: String, CaseIterable, Identifiable {
    case fantasy, city, ocean, retro, space, nature, animals, abstract

    static let atmospheres = ["dusk", "mist", "sun", "moon", "neon", "flash", "ink"]
    var id: String { rawValue }
    var title: String { "artwork.theme.\(rawValue)" }
    var asset: String { "CoverTheme-\(rawValue)" }
    var subjects: [String] {
        ["artwork.prompt.\(rawValue)", "artwork.prompt.\(rawValue).2", "artwork.prompt.\(rawValue).3"]
    }
    var atmosphere: String {
        switch self {
        case .fantasy, .nature: "mist"
        case .city: "neon"
        case .ocean, .animals: "sun"
        case .space: "moon"
        case .retro: "flash"
        case .abstract: "ink"
        }
    }
}
