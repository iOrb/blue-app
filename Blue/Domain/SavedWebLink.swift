import Foundation

/// The original field stays plain text. A named address uses one line: Name — https://example.com.
struct SavedWebLink: Equatable, Sendable {
    let url: URL
    let name: String?

    static func address(_ text: String) -> URL? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains(where: \.isWhitespace) else { return nil }
        var candidate = raw
        if URLComponents(string: raw)?.scheme == nil {
            guard let match = detector?.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
                match.range == NSRange(raw.startIndex..., in: raw), let detected = match.url,
                ["http", "https"].contains(detected.scheme?.lowercased() ?? ""), detected.host != nil
            else { return nil }
            candidate = "https://" + raw
        }
        guard let parts = URLComponents(string: candidate),
            ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.host?.isEmpty == false
        else { return nil }
        return parts.url
    }

    static func line(_ text: String) -> SavedWebLink? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.contains(where: \.isNewline) else { return nil }
        if let url = address(raw) { return SavedWebLink(url: url, name: nil) }
        if let divider = raw.range(of: " — ", options: .backwards),
            let url = address(String(raw[divider.upperBound...]))
        {
            return SavedWebLink(url: url, name: String(raw[..<divider.lowerBound]))
        }
        if raw.hasPrefix("["), raw.hasSuffix(")"), let divider = raw.range(of: "]("),
            let url = address(String(raw[divider.upperBound...].dropLast()))
        {
            return SavedWebLink(url: url, name: String(raw[..<divider.lowerBound].dropFirst()))
        }
        return nil
    }

    var line: String {
        if let name, !name.isEmpty { return name + " — " + url.absoluteString }
        return url.absoluteString
    }

    var host: String {
        let host = url.host(percentEncoded: false) ?? ""
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var site: String {
        let root = host.split(separator: ".").first.map(String.init) ?? host
        return root.prefix(1).uppercased() + root.dropFirst()
    }

    var label: String {
        if let name, !name.isEmpty, Self.address(name) == nil { return name }
        return pathName ?? site
    }

    // Read a published path or handle locally. Query strings and opaque identifiers never become captions.
    private var pathName: String? {
        let path = url.path(percentEncoded: false)
        guard var slug = path.split(separator: "/").last.map(String.init) else { return nil }
        if slug.hasPrefix("@"), slug.count > 1 { return String(slug.prefix(80)) }
        for ext in [".html", ".htm"] where slug.lowercased().hasSuffix(ext) { slug.removeLast(ext.count) }
        let words = slug.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " })
        if words.count == 1 {
            guard url.query() == nil, (3...24).contains(slug.count), slug == slug.lowercased(),
                slug.allSatisfy(\.isLetter),
                !["index", "watch", "view", "profile", "home", "login", "search"].contains(slug)
            else { return nil }
            return slug.prefix(1).uppercased() + slug.dropFirst()
        }
        guard (2...35).contains(words.count), words.filter({ $0.contains(where: \.isLetter) }).count >= 2,
            words.allSatisfy({
                $0.count <= 28 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "’" || $0 == "'" }
            })
        else { return nil }
        let title = words.joined(separator: " ")
        return title.prefix(1).uppercased() + title.dropFirst()
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    struct Match {
        let range: Range<String.Index>
        let link: SavedWebLink
    }
    static func matches(in text: String) -> [Match] {
        var hits: [Match] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .byLines) { substring, range, _, _ in
            guard let substring else { return }
            if let link = line(substring) {
                hits.append(Match(range: range, link: link))
                return
            }
            let results = detector?.matches(in: text, range: NSRange(range, in: text)) ?? []
            for match in results {
                guard let span = Range(match.range, in: text), let url = match.url,
                    address(url.absoluteString) != nil
                else { continue }
                let start = hits.last.map { max($0.range.upperBound, range.lowerBound) } ?? range.lowerBound
                guard start <= span.lowerBound else { continue }
                let before = text[start..<span.lowerBound]
                if before.hasSuffix("]("), text[span.upperBound...].first == ")",
                    let open = before.dropLast(2).lastIndex(of: "[")
                {
                    hits.append(
                        Match(
                            range: open..<text.index(after: span.upperBound),
                            link: SavedWebLink(url: url, name: String(before[open...].dropFirst().dropLast(2)))))
                } else {
                    hits.append(Match(range: span, link: SavedWebLink(url: url, name: nil)))
                }
            }
        }
        return hits
    }

    static func migratingTitle(of record: Record, fields: [FieldDefinition]) -> Record {
        let linkFields = fields.filter(\.isLinkText)
        let savedLinks = linkFields.flatMap { field in
            (record.values[field.id]?.text ?? "").components(separatedBy: .newlines).compactMap(line)
        }
        var updated = record
        if let delimiter = record.title.range(of: " · ", options: .backwards),
            let ordinal = Int(record.title[delimiter.upperBound...]), ordinal > 0,
            let link = savedLinks.first(where: {
                $0.host.caseInsensitiveCompare(String(record.title[..<delimiter.lowerBound])) == .orderedSame
            })
        {
            let name = link.label
            updated.title = name == link.site ? "\(link.site) · \(ordinal)" : name
            let words = name.split(separator: " ")
            if words.count > 9, record.markdown.key == nil {
                updated.title = words.prefix(8).joined(separator: " ") + "…"
                func includingName(_ body: String) -> String {
                    if body.contains(name) { return body }
                    return body.isEmpty ? name : body + "\n\n" + name
                }
                updated.markdown = .bilingual(
                    includingName(record.markdown.english), includingName(record.markdown.spanish))
            }
        } else {
            let hits = matches(in: record.title)
            guard !hits.isEmpty else { return record }
            // A bare domain can be a deliberate brand name. Only change it when its saved address corroborates it.
            guard
                hits.contains(where: {
                    let raw = record.title[$0.range].lowercased()
                    return raw.contains("://") || raw.hasPrefix("www.") || savedLinks.contains($0.link)
                })
            else { return record }
            var caption = record.title
            for hit in hits.reversed() { caption.replaceSubrange(hit.range, with: "") }
            caption = caption.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " ·|—–-:()[]"))
            updated.title = caption.isEmpty ? hits[0].link.label : caption
            var known = Set(savedLinks.map(\.url))
            let missing = hits.map(\.link).filter { known.insert($0.url).inserted }
            if !missing.isEmpty {
                let lines = missing.map(\.line).joined(separator: "\n")
                if linkFields.count == 1, let field = linkFields.first {
                    let old = record.values[field.id]?.text ?? ""
                    let appended = old.isEmpty ? lines : old + "\n" + lines
                    guard appended.count <= 10_000 else { return record }
                    updated.values[field.id] = .text(appended)
                } else {
                    guard record.markdown.key == nil else { return record }
                    func append(_ body: String) -> String { body.isEmpty ? lines : body + "\n\n" + lines }
                    updated.markdown = .bilingual(append(record.markdown.english), append(record.markdown.spanish))
                }
            }
        }
        guard updated != record, !updated.title.isEmpty, (try? Validation.title(updated.title)) != nil,
            record.revision < Int.max
        else {
            return record
        }
        updated.revision += 1
        return updated
    }
}
