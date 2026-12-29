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
            usageMonth,
            usageCharactersToday,
            usageDay,
            usageCharactersDeepL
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
    // characters sent to Google in usageMonth ("yyyy-MM"), for the quota estimate
    let usageCharacters = SettingsKey<Int>("Translation.usageCharacters", default: 0)
    let usageMonth = SettingsKey<String>("Translation.usageMonth", default: "")
    // characters sent today (either provider), resets daily
    let usageCharactersToday = SettingsKey<Int>("Translation.usageCharactersToday", default: 0)
    let usageDay = SettingsKey<String>("Translation.usageDay", default: "")
    // DeepL free characters are one-time, not monthly, so this never resets
    let usageCharactersDeepL = SettingsKey<Int>("Translation.usageCharactersDeepL", default: 0)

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

    static var currentDay: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    /// Google characters used this month, resetting when the month rolls over.
    var charactersUsedThisMonth: Int {
        usageMonth.get() == Self.currentMonth ? usageCharacters.get() : 0
    }

    var charactersUsedToday: Int {
        usageDay.get() == Self.currentDay ? usageCharactersToday.get() : 0
    }

    // MARK: - Quota estimate

    /// Free characters for the current provider: Google renews monthly,
    /// DeepL's developer grant is one-time.
    var quotaLimit: Int {
        isGoogle ? 500_000 : 1_000_000
    }

    var charactersUsedForQuota: Int {
        isGoogle ? charactersUsedThisMonth : usageCharactersDeepL.get()
    }

    var charactersRemaining: Int {
        max(0, quotaLimit - charactersUsedForQuota)
    }

    var quotaPercentUsed: Double {
        Double(charactersUsedForQuota) / Double(quotaLimit) * 100
    }

    /// First of next month for Google; DeepL's grant doesn't reset.
    var quotaResetDate: Date? {
        guard isGoogle else { return nil }
        let calendar = Calendar.current
        guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: Date()) else {
            return nil
        }
        return calendar.date(from: calendar.dateComponents([.year, .month], from: nextMonth))
    }

    private var percentText: String {
        let percent = quotaPercentUsed
        if percent > 0, percent < 1 {
            return "<1%"
        }
        return percent.formatted(.number.precision(.fractionLength(0...1))) + "%"
    }

    /// One-line quota summary. App-tracked estimate only; the provider's
    /// console is the source of truth.
    var quotaSummaryText: String {
        let used = charactersUsedForQuota.formatted()
        let limit = quotaLimit.formatted()
        let remaining = charactersRemaining.formatted()
        let today = charactersUsedToday.formatted()
        if isGoogle {
            var text = "About \(used) of \(limit) free characters used this month "
                + "(\(percentText)), about \(remaining) left."
            if let reset = quotaResetDate {
                let date = reset.formatted(.dateTime.month(.abbreviated).day().year())
                text += " Resets \(date)."
            }
            text += " Today: about \(today). Estimate tracked in-app; "
                + "Google Cloud console is the source of truth. Cached pages are free."
            return text
        }
        return "About \(used) of \(limit) one-time free characters used "
            + "(\(percentText)), about \(remaining) left. No monthly reset. "
            + "Today: about \(today). Estimate tracked in-app; "
            + "your DeepL account page is the source of truth. Cached pages are free."
    }

    func recordUsage(characters: Int) {
        if isGoogle {
            let month = Self.currentMonth
            if usageMonth.get() != month {
                usageMonth.set(month)
                usageCharacters.set(characters)
            } else {
                usageCharacters.set(usageCharacters.get() + characters)
            }
        } else {
            usageCharactersDeepL.set(usageCharactersDeepL.get() + characters)
        }
        let day = Self.currentDay
        if usageDay.get() != day {
            usageDay.set(day)
            usageCharactersToday.set(characters)
        } else {
            usageCharactersToday.set(usageCharactersToday.get() + characters)
        }
    }
}
