//
//  TranslationSettings.swift
//  Aidoku
//

import Foundation

struct TranslationSettings: Sendable {
    var keys: [any SettingsDefault] {
        [
            enable,
            autoTranslate,
            autoTranslateChapter,
            provider,
            googleAPIKey,
            deeplAPIKey,
            sourceLanguage,
            targetLanguage,
            usageCharacters,
            usageMonth
        ]
    }

    let enable = SettingsKey<Bool>("Translation.enable", default: false)
    let autoTranslate = SettingsKey<Bool>("Translation.autoTranslate", default: false)
    let autoTranslateChapter = SettingsKey<Bool>("Translation.autoTranslateChapter", default: false)
    // "google" or "deepl"
    let provider = SettingsKey<String>("Translation.provider", default: "google")
    let googleAPIKey = SettingsKey<String>("Translation.googleAPIKey", default: "")
    let deeplAPIKey = SettingsKey<String>("Translation.deeplAPIKey", default: "")
    // "auto" or a language code like "ja", "ko", "zh"
    let sourceLanguage = SettingsKey<String>("Translation.sourceLanguage", default: "auto")
    let targetLanguage = SettingsKey<String>("Translation.targetLanguage", default: "en")
    // characters sent to the provider in usageMonth ("yyyy-MM"), for the quota estimate
    let usageCharacters = SettingsKey<Int>("Translation.usageCharacters", default: 0)
    let usageMonth = SettingsKey<String>("Translation.usageMonth", default: "")

    var isGoogle: Bool {
        provider.get() != "deepl"
    }

    var apiKey: String {
        (isGoogle ? googleAPIKey.get() : deeplAPIKey.get())
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasAPIKey: Bool {
        !apiKey.isEmpty
    }

    static var currentMonth: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: Date())
    }

    /// Characters used this month, resetting when the month rolls over.
    var charactersUsedThisMonth: Int {
        usageMonth.get() == Self.currentMonth ? usageCharacters.get() : 0
    }

    func recordUsage(characters: Int) {
        let month = Self.currentMonth
        if usageMonth.get() != month {
            usageMonth.set(month)
            usageCharacters.set(characters)
        } else {
            usageCharacters.set(usageCharacters.get() + characters)
        }
    }
}
