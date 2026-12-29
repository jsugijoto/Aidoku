//
//  SumidokuModels.swift
//  Aidoku
//

import AidokuRunner
import Foundation

struct SumidokuServerSource: Decodable, Sendable {
    let id: Int
    let name: String
    let languages: [String]?
    let enabled: Bool?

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
    let options: [String]?
}

struct SumidokuMangaPage: Decodable, Sendable {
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

struct SumidokuManga: Decodable, Sendable {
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
