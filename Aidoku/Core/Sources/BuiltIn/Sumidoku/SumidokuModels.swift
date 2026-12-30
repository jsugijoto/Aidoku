//
//  SumidokuModels.swift
//  Aidoku
//

import AidokuRunner
import Foundation

struct SumidokuServerSource: Codable, Sendable {
    let id: Int
    let name: String
    let languages: [String]?
    let enabled: Bool?
    let contentRating: Int?

    var displayName: String {
        let language = languages?.first ?? ""
        if language.isEmpty || language == "multi" {
            return name
        }
        return "\(name) (\(language.uppercased()))"
    }
}

struct SumidokuListing: Decodable, Sendable {
    let id: String
    let name: String?
    let kind: String?
}

struct SumidokuFilter: Decodable, Sendable {
    let id: String
    let type: String
    let title: String?
    let options: [String]?
    let ids: [String]?
    let placeholder: String?
    let name: String?
    let text: String?
    let canAscend: Bool?
    let canExclude: Bool?
    let isGenre: Bool?
    let usesTagStyle: Bool?
    let hideFromHeader: Bool?
    let defaultIncluded: [String]?
    let defaultExcluded: [String]?
    let min: Float?
    let max: Float?
    let decimal: Bool?
    // sort default is an object, select/check defaults are scalars,
    // so decode the raw value and pick out what applies
    let defaultValue: SumidokuFilterDefault?

    enum CodingKeys: String, CodingKey {
        case id, type, title, options, ids, placeholder, name, text
        case canAscend = "can_ascend"
        case canExclude = "can_exclude"
        case isGenre = "is_genre"
        case usesTagStyle = "uses_tag_style"
        case hideFromHeader = "hide_from_header"
        case defaultIncluded = "default_included"
        case defaultExcluded = "default_excluded"
        case min, max, decimal
        case defaultValue = "default"
    }
}

enum SumidokuFilterDefault: Decodable, Sendable {
    case sort(index: Int, ascending: Bool)
    case string(String)
    case bool(Bool)
    case number(Double)

    private enum CodingKeys: String, CodingKey {
        case index, ascending
    }

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self),
           let index = try? container.decode(Int.self, forKey: .index) {
            self = .sort(
                index: index,
                ascending: (try? container.decode(Bool.self, forKey: .ascending)) ?? false
            )
            return
        }
        let single = try decoder.singleValueContainer()
        if let value = try? single.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? single.decode(String.self) {
            self = .string(value)
        } else if let value = try? single.decode(Double.self) {
            self = .number(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: single,
                debugDescription: "unsupported filter default"
            )
        }
    }

    var stringValue: String? {
        switch self {
            case let .string(value): value
            case let .number(value): value == value.rounded() ? String(Int(value)) : String(value)
            default: nil
        }
    }

    var boolValue: Bool? {
        if case let .bool(value) = self { value } else { nil }
    }
}

// filter values in the shape sumidoku forwards to the source
enum SumidokuFilterValue: Encodable, Sendable {
    case text(id: String, value: String)
    case sort(id: String, index: Int, ascending: Bool)
    case check(id: String, value: Int)
    case select(id: String, value: String)
    case multiselect(id: String, included: [String], excluded: [String])
    case range(id: String, from: Float?, to: Float?)

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
            case let .text(id, value):
                try container.encode(TextValue(id: id, value: value), forKey: .text)
            case let .sort(id, index, ascending):
                try container.encode(SortValue(id: id, index: index, ascending: ascending), forKey: .sort)
            case let .check(id, value):
                try container.encode(CheckValue(id: id, value: value), forKey: .check)
            case let .select(id, value):
                try container.encode(SelectValue(id: id, value: value), forKey: .select)
            case let .multiselect(id, included, excluded):
                try container.encode(
                    MultiSelectValue(id: id, included: included, excluded: excluded),
                    forKey: .multiselect
                )
            case let .range(id, from, to):
                try container.encode(RangeValue(id: id, from: from, to: to), forKey: .range)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case text = "Text"
        case sort = "Sort"
        case check = "Check"
        case select = "Select"
        case multiselect = "MultiSelect"
        case range = "Range"
    }

    private struct TextValue: Encodable { let id: String; let value: String }
    private struct SortValue: Encodable { let id: String; let index: Int; let ascending: Bool }
    private struct CheckValue: Encodable { let id: String; let value: Int }
    private struct SelectValue: Encodable { let id: String; let value: String }
    private struct MultiSelectValue: Encodable {
        let id: String
        let included: [String]
        let excluded: [String]
    }
    private struct RangeValue: Encodable { let id: String; let from: Float?; let to: Float? }
}

struct SumidokuMangaPage: Codable, Sendable {
    let entries: [SumidokuManga]
    let hasNextPage: Bool?
}

struct SumidokuGlobalSearch: Decodable, Sendable {
    let sources: [Section]

    struct Section: Decodable, Sendable {
        let entries: [SumidokuManga]?
        let hasNextPage: Bool?
    }
}

struct SumidokuIdResponse: Decodable, Sendable {
    let id: Int
}

struct SumidokuAuthStatus: Decodable, Sendable {
    let enabled: Bool
}

struct SumidokuLoginResponse: Decodable, Sendable {
    let token: String
}

struct SumidokuManga: Codable, Sendable {
    static let adultTags: Set<String> = [
        "adult", "hentai", "pornographic", "erotica", "smut", "mature", "18+", "r18"
    ]

    let id: Int?
    let sourceId: Int?
    let inLibrary: Bool?
    let key: String
    let title: String
    let cover: String?
    let artists: [String]?
    let authors: [String]?
    let description: String?
    let url: String?
    let tags: [String]?
    let status: String?
    let contentRating: String?
    let viewer: String?

    enum CodingKeys: String, CodingKey {
        case id
        case sourceId
        case inLibrary
        case key
        case title
        case cover
        case artists
        case authors
        case description
        case url
        case tags
        case status
        case contentRating = "content_rating"
        case viewer
    }

    // registered series use their server id, everything else keeps the
    // source + key pair until it's opened and registered
    var aidokuKey: String {
        if let id {
            "m:\(id)"
        } else {
            "s:\(sourceId ?? 0):\(key)"
        }
    }

    // adult enough to hide when the hide 18+ setting is on: nsfw
    // rating, or an adult tag on sources that don't rate entries.
    // listing/search payloads usually carry neither (rating unknown,
    // no tags), so server-side genre/rating exclusions and hiding
    // primarily-nsfw sources do the heavy lifting; this catches
    // what does arrive rated or tagged, plus obvious titles
    var isAdult: Bool {
        if contentRating?.lowercased() == "nsfw" {
            return true
        }
        if (tags ?? []).contains(where: {
            Self.adultTags.contains($0.trimmingCharacters(in: .whitespaces).lowercased())
        }) {
            return true
        }
        if title.contains("18+") { return true }
        // cheap substring gate before splitting the title into words;
        // runs on every listing entry
        let lowered = title.lowercased()
        guard lowered.contains("hentai") else { return false }
        return lowered.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .contains("hentai")
    }

    func intoManga(sourceKey: String, baseUrl: URL, keyOverride: String? = nil) -> AidokuRunner.Manga {
        let coverUrl: String? = if let id {
            URL(string: "api/v1/manga/\(id)/cover", relativeTo: baseUrl)?.absoluteString
        } else if let cover, !cover.isEmpty {
            if cover.hasPrefix("http://") || cover.hasPrefix("https://") {
                // proxy through the server so source headers/cookies apply
                URL(
                    string: "api/v1/sources/\(sourceId ?? 0)/image?url=\(cover.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? cover)",
                    relativeTo: baseUrl
                )?.absoluteString
            } else {
                URL(string: String(cover.drop(while: { $0 == "/" })), relativeTo: baseUrl)?.absoluteString
            }
        } else {
            nil
        }

        let status: AidokuRunner.PublishingStatus = switch status {
            case "Ongoing": .ongoing
            case "Completed": .completed
            case "Cancelled": .cancelled
            case "Hiatus": .hiatus
            default: .unknown
        }
        let contentRating: AidokuRunner.ContentRating = switch contentRating {
            case "Safe": .safe
            case "Suggestive": .suggestive
            case "NSFW": .nsfw
            default: .unknown
        }
        let viewer: AidokuRunner.Viewer = switch viewer {
            case "LeftToRight": .leftToRight
            case "Vertical": .vertical
            case "Webtoon": .webtoon
            case "RightToLeft": .rightToLeft
            default: .unknown
        }

        return .init(
            sourceKey: sourceKey,
            key: keyOverride ?? aidokuKey,
            title: title,
            cover: coverUrl,
            artists: artists?.isEmpty == false ? artists : nil,
            authors: authors?.isEmpty == false ? authors : nil,
            description: description?.isEmpty == false ? description : nil,
            url: url.flatMap { $0.isEmpty ? nil : URL(string: $0) },
            tags: tags ?? [],
            status: status,
            contentRating: contentRating,
            viewer: viewer
        )
    }
}

struct SumidokuChapter: Decodable, Sendable {
    let id: Int
    let title: String?
    let chapterNumber: Float?
    let volumeNumber: Float?
    let dateUploaded: Int?
    let scanlators: [String]?
    let url: String?
    let language: String?
    let locked: Bool?
    let isRead: Bool?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case chapterNumber = "chapter_number"
        case volumeNumber = "volume_number"
        case dateUploaded = "date_uploaded"
        case scanlators
        case url
        case language
        case locked
        case isRead
    }

    func intoChapter() -> AidokuRunner.Chapter {
        .init(
            key: "\(id)",
            title: title?.isEmpty == false ? title : nil,
            chapterNumber: chapterNumber,
            volumeNumber: volumeNumber,
            dateUploaded: dateUploaded.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            scanlators: scanlators?.isEmpty == false ? scanlators : nil,
            url: url.flatMap { $0.isEmpty ? nil : URL(string: $0) },
            language: language?.isEmpty == false ? language : nil,
            locked: locked ?? false
        )
    }
}

struct SumidokuPage: Decodable, Sendable {
    let index: Int
    let content: Content?

    enum Content: Decodable, Sendable {
        case text(String)
        case other

        private enum CodingKeys: String, CodingKey {
            case text = "Text"
        }

        init(from decoder: Decoder) throws {
            if
                let container = try? decoder.container(keyedBy: CodingKeys.self),
                let text = try? container.decode(String.self, forKey: .text)
            {
                self = .text(text)
            } else {
                self = .other
            }
        }
    }
}

// one ndjson line from a streaming register/refresh: partial
// manga snapshots while the source scrapes, then a terminal
// final or error event
struct SumidokuStreamEvent: Decodable, Sendable {
    let type: String
    let manga: SumidokuPartialManga?
    let payload: SumidokuIdResponse?
    let error: StreamError?

    struct StreamError: Decodable, Sendable {
        let code: String?
        let message: String?
    }
}

// a source's partial manga snapshot, in the aidoku source
// shape rather than sumidoku's db shape. chapter keys are the
// source's own, not server chapter ids, so partial chapters
// are display-only placeholders until the final list lands
struct SumidokuPartialManga: Decodable, Sendable {
    let key: String?
    let title: String?
    let cover: String?
    let artists: [String]?
    let authors: [String]?
    let description: String?
    let url: String?
    let tags: [String]?
    let status: String?
    let contentRating: String?
    let viewer: String?
    let chapters: [SumidokuPartialChapter]?

    enum CodingKeys: String, CodingKey {
        case key, title, cover, artists, authors, description, url, tags, status, viewer, chapters
        case contentRating = "content_rating"
    }

    func intoManga(
        sourceKey: String,
        serverSourceId: Int,
        baseUrl: URL,
        keyOverride: String,
        fallbackTitle: String
    ) -> AidokuRunner.Manga {
        var manga = SumidokuManga(
            id: nil,
            sourceId: serverSourceId,
            inLibrary: nil,
            key: key ?? "",
            title: title?.isEmpty == false ? title! : fallbackTitle,
            cover: cover,
            artists: artists,
            authors: authors,
            description: description,
            url: url,
            tags: tags,
            status: status,
            contentRating: contentRating,
            viewer: viewer
        ).intoManga(sourceKey: sourceKey, baseUrl: baseUrl, keyOverride: keyOverride)
        if let chapters {
            manga.chapters = chapters.map { $0.intoPlaceholderChapter() }
        }
        return manga
    }
}

struct SumidokuPartialChapter: Decodable, Sendable {
    let key: String
    let title: String?
    let chapterNumber: Float?
    let volumeNumber: Float?
    let dateUploaded: Int?
    let scanlators: [String]?
    let url: String?
    let language: String?

    enum CodingKeys: String, CodingKey {
        case key, title, scanlators, url, language
        case chapterNumber = "chapter_number"
        case volumeNumber = "volume_number"
        case dateUploaded = "date_uploaded"
    }

    // locked so it can't open the reader before the real
    // chapter list (with server ids) replaces it
    func intoPlaceholderChapter() -> AidokuRunner.Chapter {
        .init(
            key: "partial:\(key)",
            title: title?.isEmpty == false ? title : nil,
            chapterNumber: chapterNumber,
            volumeNumber: volumeNumber,
            dateUploaded: dateUploaded.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            scanlators: ["Loading chapters…"],
            url: url.flatMap { $0.isEmpty ? nil : URL(string: $0) },
            language: language?.isEmpty == false ? language : nil,
            locked: true
        )
    }
}
