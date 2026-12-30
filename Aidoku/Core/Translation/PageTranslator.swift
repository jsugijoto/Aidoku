//
//  PageTranslator.swift
//  Aidoku
//
//  OCRs a manga page with Vision and translates the text blocks
//  with Google Cloud Translation (Basic v2) or DeepL.
//

import UIKit
import Vision

struct TranslatedTextBlock: Codable, Equatable {
    let original: String
    let translated: String
    // normalized rect in Vision coordinates (origin bottom-left, 0...1)
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    var normalizedRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

extension Notification.Name {
    /// Posted once per period when usage crosses 80% / 95% of free quota.
    static let translationQuotaThreshold = Notification.Name("Translation.quotaThreshold")
}

enum PageTranslationError: LocalizedError {
    case noAPIKey
    case noTextFound
    case quotaExceeded
    // estimated characters would pass the free quota; caller may confirm
    case wouldExceedQuota(estimatedCharacters: Int)
    case invalidAPIKey
    case offline
    case provider(String)

    var errorDescription: String? {
        switch self {
            case .noAPIKey:
                return "No translation API key set. Add one in Settings, Translation."
            case .noTextFound:
                return "No translatable text found on this page. If the page has text, try setting Source Language in Settings, Translation."
            case .quotaExceeded:
                return "Translation quota exceeded for this month."
            case .wouldExceedQuota(let estimated):
                return "Stopped before exceeding the free quota.\n\n"
                    + AppSettings.translation.quotaWarningText(estimatedCharacters: estimated)
            case .invalidAPIKey:
                return "The translation API key was rejected. Check it in Settings, Translation."
            case .offline:
                return "You're offline, translation needs a connection."
            case .provider(let message):
                return message
        }
    }
}

enum PageTranslator {
    struct OCRBlock {
        var text: String
        var rect: CGRect // Vision normalized coordinates
    }

    // MARK: - Public

    /// OCR + translate one page image. Returns blocks ready to overlay.
    /// Throws wouldExceedQuota instead of billing past the free quota,
    /// unless the user explicitly confirmed with allowExceedingQuota.
    static func translate(
        image: UIImage,
        allowExceedingQuota: Bool = false
    ) async throws -> [TranslatedTextBlock] {
        let settings = AppSettings.translation
        guard settings.hasAPIKey else { throw PageTranslationError.noAPIKey }

        let blocks = try await ocr(image: image, sourceLanguage: settings.sourceLanguage.get())
        let translatable = blocks.filter { shouldTranslate($0.text, targetLanguage: settings.targetLanguage.get()) }
        guard !translatable.isEmpty else { throw PageTranslationError.noTextFound }

        let texts = translatable.map(\.text)
        let characters = texts.reduce(0) { $0 + $1.count }
        // hard guard: never silently bill past the free quota
        if settings.warnBeforeExceedingQuota.get(), !allowExceedingQuota,
           settings.wouldExceedQuota(estimatedCharacters: characters) {
            throw PageTranslationError.wouldExceedQuota(estimatedCharacters: characters)
        }
        let translated = try await translateTexts(texts)
        settings.recordUsage(characters: characters)
        if let threshold = settings.crossedQuotaThreshold() {
            NotificationCenter.default.post(
                name: .translationQuotaThreshold,
                object: nil,
                userInfo: ["threshold": threshold]
            )
        }

        let result: [TranslatedTextBlock] = zip(translatable, translated).compactMap { block, translation in
            let trimmed = translation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return TranslatedTextBlock(
                original: block.text,
                translated: trimmed,
                x: block.rect.origin.x,
                y: block.rect.origin.y,
                width: block.rect.width,
                height: block.rect.height
            )
        }
        guard !result.isEmpty else { throw PageTranslationError.noTextFound }
        return result
    }

    /// Skip blocks that are already in the target language (mostly ASCII for English),
    /// so sound effects and English signs don't burn quota.
    static func shouldTranslate(_ text: String, targetLanguage: String) -> Bool {
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard letters.count >= 2 else { return false }
        if targetLanguage == "en" {
            let ascii = letters.filter { $0.isASCII }.count
            if Double(ascii) / Double(letters.count) > 0.9 {
                return false
            }
        }
        return true
    }

    // MARK: - OCR

    static func ocr(image: UIImage, sourceLanguage: String) async throws -> [OCRBlock] {
        guard let cgImage = image.cgImage else { throw PageTranslationError.noTextFound }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = recognitionLanguages(for: sourceLanguage)
        if sourceLanguage == "auto", #available(iOS 16.0, *) {
            request.automaticallyDetectsLanguage = true
        }

        let observations: [VNRecognizedTextObservation] = try await withCheckedThrowingContinuation { continuation in
            let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try handler.perform([request])
                    continuation.resume(returning: request.results ?? [])
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        let lines: [OCRBlock] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first, candidate.confidence > 0.3 else {
                return nil
            }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return OCRBlock(text: text, rect: observation.boundingBox)
        }
        return group(lines)
    }

    static func recognitionLanguages(for sourceLanguage: String) -> [String] {
        switch sourceLanguage {
            case "ja": return ["ja-JP"]
            case "ko": return ["ko-KR"]
            case "zh": return ["zh-Hans", "zh-Hant"]
            case "en": return ["en-US"]
            default: return ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US"]
        }
    }

    /// Merge OCR lines that sit close together into one speech-bubble block.
    /// Vision rects are normalized with origin at bottom-left.
    static func group(_ lines: [OCRBlock]) -> [OCRBlock] {
        // top of page first
        let sorted = lines.sorted { $0.rect.maxY > $1.rect.maxY }
        var blocks: [OCRBlock] = []
        for line in sorted {
            if let index = blocks.firstIndex(where: { shouldMerge($0.rect, line.rect) }) {
                blocks[index].text += " " + line.text
                blocks[index].rect = blocks[index].rect.union(line.rect)
            } else {
                blocks.append(line)
            }
        }
        return blocks
    }

    private static func shouldMerge(_ a: CGRect, _ b: CGRect) -> Bool {
        let verticalGap = max(a.minY - b.maxY, b.minY - a.maxY)
        let lineHeight = max(a.height, b.height)
        guard verticalGap < lineHeight * 0.9 else { return false }
        // horizontal overlap, or close side by side (vertical text columns)
        let horizontalOverlap = min(a.maxX, b.maxX) - max(a.minX, b.minX)
        let horizontalGap = max(a.minX - b.maxX, b.minX - a.maxX)
        return horizontalOverlap > -0.02 || horizontalGap < 0.03
    }

    // MARK: - Translation providers

    static func translateTexts(_ texts: [String]) async throws -> [String] {
        let settings = AppSettings.translation
        guard settings.hasAPIKey else { throw PageTranslationError.noAPIKey }
        if settings.isGoogle {
            return try await googleTranslate(
                texts,
                apiKey: settings.apiKey,
                source: settings.sourceLanguage.get(),
                target: settings.targetLanguage.get()
            )
        } else {
            return try await deeplTranslate(
                texts,
                apiKey: settings.apiKey,
                source: settings.sourceLanguage.get(),
                target: settings.targetLanguage.get()
            )
        }
    }

    static func googleRequest(texts: [String], apiKey: String, source: String, target: String) -> URLRequest {
        var components = URLComponents(string: "https://translation.googleapis.com/language/translate/v2")!
        components.queryItems = [URLQueryItem(name: "key", value: apiKey)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "q": texts,
            "target": target,
            "format": "text"
        ]
        if source != "auto" {
            body["source"] = source
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    private struct GoogleResponse: Decodable {
        struct Data: Decodable {
            struct Translation: Decodable {
                let translatedText: String
            }
            let translations: [Translation]
        }
        let data: Data
    }

    static func googleTranslate(_ texts: [String], apiKey: String, source: String, target: String) async throws -> [String] {
        let request = googleRequest(texts: texts, apiKey: apiKey, source: source, target: target)
        let data = try await perform(request)
        do {
            let response = try JSONDecoder().decode(GoogleResponse.self, from: data)
            return response.data.translations.map { decodeHTMLEntities($0.translatedText) }
        } catch {
            throw PageTranslationError.provider("Unexpected response from Google Translate.")
        }
    }

    static func deeplRequest(texts: [String], apiKey: String, source: String, target: String) -> URLRequest {
        // free keys end in :fx and use the free endpoint
        let host = apiKey.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
        var request = URLRequest(url: URL(string: "https://\(host)/v2/translate")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("DeepL-Auth-Key \(apiKey)", forHTTPHeaderField: "Authorization")
        var body: [String: Any] = [
            "text": texts,
            "target_lang": target == "en" ? "EN-US" : target.uppercased()
        ]
        if source != "auto" {
            body["source_lang"] = source.uppercased()
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    private struct DeepLResponse: Decodable {
        struct Translation: Decodable {
            let text: String
        }
        let translations: [Translation]
    }

    static func deeplTranslate(_ texts: [String], apiKey: String, source: String, target: String) async throws -> [String] {
        let request = deeplRequest(texts: texts, apiKey: apiKey, source: source, target: target)
        let data = try await perform(request)
        do {
            let response = try JSONDecoder().decode(DeepLResponse.self, from: data)
            return response.translations.map(\.text)
        } catch {
            throw PageTranslationError.provider("Unexpected response from DeepL.")
        }
    }

    private static func perform(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch let error as URLError where error.code == .notConnectedToInternet || error.code == .networkConnectionLost {
            throw PageTranslationError.offline
        }
        guard let http = response as? HTTPURLResponse else {
            throw PageTranslationError.provider("Translation failed.")
        }
        switch http.statusCode {
            case 200:
                return data
            case 401, 403:
                // google uses 403 for both bad key and quota; check the body
                let body = String(data: data, encoding: .utf8) ?? ""
                if body.localizedCaseInsensitiveContains("quota") || body.localizedCaseInsensitiveContains("limit") {
                    throw PageTranslationError.quotaExceeded
                }
                throw PageTranslationError.invalidAPIKey
            case 456:
                throw PageTranslationError.quotaExceeded
            case 429:
                throw PageTranslationError.provider("Translation rate limit hit, try again in a bit.")
            default:
                throw PageTranslationError.provider("Translation failed (HTTP \(http.statusCode)).")
        }
    }

    static func decodeHTMLEntities(_ string: String) -> String {
        var result = string
        let entities = [
            "&quot;": "\"", "&#39;": "'", "&apos;": "'",
            "&lt;": "<", "&gt;": ">", "&amp;": "&"
        ]
        for (entity, replacement) in entities {
            result = result.replacingOccurrences(of: entity, with: replacement)
        }
        return result
    }
}

// MARK: - Cache

/// Per-page translation cache so re-reads don't burn quota.
/// Keyed by page identity + provider + languages.
enum PageTranslationCache {
    private static let defaultsKey = "Translation.pageCache"
    private static let maxEntries = 300
    // decoded once and kept in memory: get() runs on every page
    // display, and re-decoding up to 300 entries each time showed
    // up as scroll hitches in webtoon mode
    private static var memory: [String: [TranslatedTextBlock]]?
    private static let lock = NSLock()

    private static func load() -> [String: [TranslatedTextBlock]] {
        lock.lock()
        defer { lock.unlock() }
        if let memory { return memory }
        let decoded: [String: [TranslatedTextBlock]] =
            UserDefaults.standard.data(forKey: defaultsKey)
                .flatMap { try? JSONDecoder().decode([String: [TranslatedTextBlock]].self, from: $0) }
            ?? [:]
        memory = decoded
        return decoded
    }

    static func key(pageIdentity: String) -> String {
        let settings = AppSettings.translation
        return [
            pageIdentity,
            settings.provider.get(),
            settings.sourceLanguage.get(),
            settings.targetLanguage.get()
        ].joined(separator: "|")
    }

    static func get(pageIdentity: String) -> [TranslatedTextBlock]? {
        load()[key(pageIdentity: pageIdentity)]
    }

    static func set(_ blocks: [TranslatedTextBlock], pageIdentity: String) {
        var cache = load()
        cache[key(pageIdentity: pageIdentity)] = blocks
        if cache.count > maxEntries {
            // drop arbitrary oldest-ish entries; exact order doesn't matter much
            for key in cache.keys.prefix(cache.count - maxEntries) {
                cache.removeValue(forKey: key)
            }
        }
        lock.lock()
        memory = cache
        lock.unlock()
        if let data = try? JSONEncoder().encode(cache) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
