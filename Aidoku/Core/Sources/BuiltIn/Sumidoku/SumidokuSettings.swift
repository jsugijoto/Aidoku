//
//  SumidokuSettings.swift
//  Aidoku
//
//  server-side settings (global + per source) shown in the source
//  settings screen, written back to sumidoku on change
//

import AidokuRunner
import Foundation

enum SumidokuJSONValue: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SumidokuJSONValue])
    case object([String: SumidokuJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([SumidokuJSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: SumidokuJSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
            case .null: try container.encodeNil()
            case let .bool(value): try container.encode(value)
            case let .number(value):
                if value == value.rounded(), abs(value) < 9_007_199_254_740_992 {
                    try container.encode(Int(value))
                } else {
                    try container.encode(value)
                }
            case let .string(value): try container.encode(value)
            case let .array(value): try container.encode(value)
            case let .object(value): try container.encode(value)
        }
    }

    var string: String? {
        if case let .string(value) = self { value } else { nil }
    }

    var bool: Bool? {
        if case let .bool(value) = self { value } else { nil }
    }

    var number: Double? {
        if case let .number(value) = self { value } else { nil }
    }

    var strings: [String]? {
        if case let .array(values) = self {
            values.compactMap(\.string)
        } else {
            nil
        }
    }

    var object: [String: SumidokuJSONValue]? {
        if case let .object(value) = self { value } else { nil }
    }

    // seed the aidoku settings ui, which reads user defaults
    func seedDefaults(key: String) {
        switch self {
            case let .bool(value):
                UserDefaults.standard.set(value, forKey: key)
            case let .number(value):
                UserDefaults.standard.set(value, forKey: key)
            case let .string(value):
                UserDefaults.standard.set(value, forKey: key)
            case let .array(values):
                UserDefaults.standard.set(values.compactMap(\.string), forKey: key)
            case .null, .object:
                break
        }
    }

    static func fromDefaults(key: String, kind: String) -> SumidokuJSONValue? {
        switch kind {
            case "switch":
                UserDefaults.standard.object(forKey: key) as? Bool == nil
                    ? nil
                    : .bool(UserDefaults.standard.bool(forKey: key))
            case "stepper", "segment":
                UserDefaults.standard.object(forKey: key) == nil
                    ? nil
                    : .number(UserDefaults.standard.double(forKey: key))
            case "multi-select", "editable-list":
                UserDefaults.standard.stringArray(forKey: key).map {
                    .array($0.map { .string($0) })
                }
            default:
                UserDefaults.standard.string(forKey: key).map { .string($0) }
        }
    }
}

struct SumidokuSettingItem: Decodable, Sendable {
    let key: String
    let title: String?
    let type: String
    let value: [String: SumidokuJSONValue]?
}

struct SumidokuSourceSettingsDoc: Decodable, Sendable {
    let settings: [SumidokuSettingItem]
    let values: [String: SumidokuJSONValue]
}

struct SumidokuGlobalSettings: Decodable, Sendable {
    let library: Library
    let download: Download
    let backup: Backup

    struct Library: Decodable, Sendable {
        let updateIntervalHours: Double
        let refreshMetadata: Bool
    }

    struct Download: Decodable, Sendable {
        let autoDownloadNewChapters: Bool
        let autoDownloadLimit: Double
        let downloadFormat: String
        let downloadConcurrency: Double
        let deleteAfterManualRead: Bool
        let deleteAfterRead: Bool
        let autoSkipMangaWithUnread: Bool
        let autoIgnoreReuploads: Bool
        let downloadAhead: Bool
        let downloadAheadCount: Double
    }

    struct Backup: Decodable, Sendable {
        let enabled: Bool
        let intervalHours: Double
    }
}

extension SumidokuSourceRunner {
    struct TrackedSetting: Sendable {
        let defaultsKey: String // full user defaults key
        let serverKey: String
        let kind: String
        let sourceId: Int? // nil = global server setting
        var lastValue: SumidokuJSONValue?
    }

    // global sumidoku settings as a settings page. values are
    // seeded from the server and written back on change
    func globalSettingsPage() async -> Setting? {
        guard let global: SumidokuGlobalSettings = try? await helper.request(path: "api/v1/settings") else {
            return nil
        }
        var items: [Setting] = []

        func toggle(_ serverKey: String, _ title: String, _ value: Bool, subtitle: String? = nil) {
            let key = "srv.\(serverKey)"
            SumidokuJSONValue.bool(value).seedDefaults(key: "\(sourceKey).\(key)")
            trackedSettings[key] = .init(
                defaultsKey: "\(sourceKey).\(key)",
                serverKey: serverKey,
                kind: "switch",
                sourceId: nil,
                lastValue: .bool(value)
            )
            items.append(.init(
                key: key,
                title: title,
                notification: "server_setting",
                value: .toggle(.init(subtitle: subtitle, defaultValue: value))
            ))
        }

        func stepper(
            _ serverKey: String,
            _ title: String,
            _ value: Double,
            min: Double,
            max: Double
        ) {
            let key = "srv.\(serverKey)"
            SumidokuJSONValue.number(value).seedDefaults(key: "\(sourceKey).\(key)")
            trackedSettings[key] = .init(
                defaultsKey: "\(sourceKey).\(key)",
                serverKey: serverKey,
                kind: "stepper",
                sourceId: nil,
                lastValue: .number(value)
            )
            items.append(.init(
                key: key,
                title: title,
                notification: "server_setting",
                value: .stepper(.init(minimumValue: min, maximumValue: max, stepValue: 1, defaultValue: value))
            ))
        }

        stepper(
            "library.update_interval_hours",
            "Library Update Interval (hours)",
            global.library.updateIntervalHours,
            min: 0,
            max: 168
        )
        toggle("library.refresh_metadata", "Refresh Metadata on Update", global.library.refreshMetadata)
        toggle(
            "auto_download_new_chapters",
            "Auto-Download New Chapters",
            global.download.autoDownloadNewChapters,
            subtitle: "Snapshot new chapters of library series onto the server."
        )
        stepper("auto_download_limit", "Auto-Download Limit per Series", global.download.autoDownloadLimit, min: 0, max: 50)
        let formatKey = "srv.download_format"
        SumidokuJSONValue.string(global.download.downloadFormat)
            .seedDefaults(key: "\(sourceKey).\(formatKey)")
        trackedSettings[formatKey] = .init(
            defaultsKey: "\(sourceKey).\(formatKey)",
            serverKey: "download_format",
            kind: "select",
            sourceId: nil,
            lastValue: .string(global.download.downloadFormat)
        )
        items.append(.init(
            key: formatKey,
            title: "Download Format",
            notification: "server_setting",
            value: .select(.init(
                values: ["cbz", "folder"],
                titles: ["CBZ", "Folder"],
                defaultValue: global.download.downloadFormat
            ))
        ))
        stepper("download_concurrency", "Download Concurrency", global.download.downloadConcurrency, min: 1, max: 10)
        toggle("downloads.download_ahead", "Download Ahead", global.download.downloadAhead)
        stepper(
            "downloads.download_ahead_count",
            "Download Ahead Count",
            global.download.downloadAheadCount,
            min: 1,
            max: 20
        )
        toggle("delete_after_read", "Delete After Reading", global.download.deleteAfterRead)
        toggle("delete_after_manual_read", "Delete After Marking Read", global.download.deleteAfterManualRead)
        toggle(
            "downloads.auto_skip_manga_with_unread",
            "Skip Auto-Download if Unread",
            global.download.autoSkipMangaWithUnread
        )
        toggle(
            "downloads.auto_ignore_reuploads",
            "Ignore Reuploaded Chapters",
            global.download.autoIgnoreReuploads
        )
        toggle("backup.enabled", "Automatic Backups", global.backup.enabled)
        stepper("backup.interval_hours", "Backup Interval (hours)", global.backup.intervalHours, min: 1, max: 168)

        return .init(
            title: "Sumidoku Server",
            value: .page(.init(items: items, icon: .system(name: "server.rack", color: "#007AFF")))
        )
    }

    // one settings page per server source, from its own settings
    // doc. web logins open in-app, other login buttons are skipped
    func sourceSettingsPages() async -> [Setting] {
        guard let sources = try? await getServerSources() else { return [] }
        var pages: [(Int, Setting)?] = Array(repeating: nil, count: sources.count)
        await withTaskGroup(of: (Int, (Int, SumidokuSourceSettingsDoc)?).self) { [helper] taskGroup in
            for (index, source) in sources.enumerated() {
                taskGroup.addTask {
                    let doc: SumidokuSourceSettingsDoc? = try? await helper.request(
                        path: "api/v1/sources/\(source.id)/settings"
                    )
                    guard let doc else { return (index, nil) }
                    return (index, (source.id, doc))
                }
            }
            // collect docs first, conversion touches tracked state
            var docs: [(Int, SumidokuSourceSettingsDoc)] = []
            for await (_, result) in taskGroup {
                if let result {
                    docs.append(result)
                }
            }
            for (sourceId, doc) in docs {
                guard let source = sources.first(where: { $0.id == sourceId }) else { continue }
                let items = doc.settings.compactMap {
                    convertSetting($0, sourceId: sourceId, values: doc.values)
                }
                guard !items.isEmpty, let index = sources.firstIndex(where: { $0.id == sourceId }) else {
                    continue
                }
                pages[index] = (sourceId, .init(
                    title: source.displayName,
                    value: .page(.init(items: items))
                ))
            }
        }
        return pages.compactMap { $0?.1 }
    }

    private func convertSetting(
        _ item: SumidokuSettingItem,
        sourceId: Int,
        values: [String: SumidokuJSONValue]
    ) -> Setting? {
        let variant = item.value?.values.first?.object ?? [:]
        switch item.type {
            case "group":
                guard let rawItems = variant["items"], case let .array(raw) = rawItems else {
                    return nil
                }
                let children = raw.compactMap { rawItem -> Setting? in
                    guard let data = try? JSONEncoder().encode(rawItem),
                          let decoded = try? JSONDecoder().decode(SumidokuSettingItem.self, from: data)
                    else {
                        return nil
                    }
                    return convertSetting(decoded, sourceId: sourceId, values: values)
                }
                guard !children.isEmpty else { return nil }
                return .init(
                    title: item.title ?? "",
                    value: .group(.init(footer: variant["footer"]?.string, items: children))
                )
            case "login":
                // web logins (e.g. comix verify captcha) open in an
                // in-app webview; captured cookies are forwarded to
                // sumidoku in handleWebLogin. basic/oauth stay skipped
                guard variant["method"]?.string == "web",
                      let url = variant["url"]?.string
                else {
                    return nil
                }
                let key = "src\(sourceId).\(item.key)"
                // seed the logged-in marker from the cookies stored
                // on the server, but only while one is still fresh,
                // so an expired captcha or login shows the button
                // again instead of a stale logged-in state. account
                // logins also need the wordpress_sec cookie stored:
                // without it admin-ajax delivery stays anonymous,
                // so a login captured before that was forwarded
                // shows the button again for a one-tap re-login
                let cookieKeys = values["\(item.key).keys"]?.strings ?? []
                let cookieValues = values["\(item.key).values"]?.strings ?? []
                let fresh = zip(cookieKeys, cookieValues).contains { name, value in
                    SumidokuSourceRunner.webLoginCookieFresh(name: name, value: value)
                        && (item.key != "login" || name.hasPrefix("wordpress_sec_"))
                }
                if fresh || (item.key != "login"
                    && values[item.key]?.string == "logged_in" && cookieValues.isEmpty) {
                    UserDefaults.standard.set("logged_in", forKey: "\(sourceKey).\(key)")
                } else {
                    UserDefaults.standard.removeObject(forKey: "\(sourceKey).\(key)")
                }
                return .init(
                    key: key,
                    title: item.title ?? item.key,
                    notification: "src_login:\(sourceId):\(item.key)",
                    refreshes: ["content", "listings", "filters"],
                    value: .login(.init(
                        method: .web,
                        url: url,
                        logoutTitle: variant["logout_title"]?.string,
                        localStorageKeys: variant["local_storage_keys"]?.strings,
                        clearCookiesOnLogOut: variant["clear_cookies_on_log_out"]?.bool ?? false
                    ))
                )
            case "button", "custom":
                return nil
            default:
                break
        }

        let key = "src\(sourceId).\(item.key)"
        let current = values[item.key]
        if let current {
            current.seedDefaults(key: "\(sourceKey).\(key)")
        }
        trackedSettings[key] = .init(
            defaultsKey: "\(sourceKey).\(key)",
            serverKey: item.key,
            kind: item.type,
            sourceId: sourceId,
            lastValue: current
        )

        let value: Setting.Value
        switch item.type {
            case "switch":
                value = .toggle(.init(
                    subtitle: variant["subtitle"]?.string,
                    defaultValue: current?.bool ?? variant["default"]?.bool ?? false
                ))
            case "select":
                value = .select(.init(
                    values: variant["values"]?.strings ?? [],
                    titles: variant["titles"]?.strings,
                    defaultValue: current?.string ?? variant["default"]?.string
                ))
            case "multi-select":
                value = .multiselect(.init(
                    values: variant["values"]?.strings ?? [],
                    titles: variant["titles"]?.strings,
                    defaultValue: current?.strings ?? variant["default"]?.strings
                ))
            case "stepper":
                value = .stepper(.init(
                    minimumValue: variant["minimumValue"]?.number ?? 0,
                    maximumValue: variant["maximumValue"]?.number ?? 100,
                    stepValue: variant["stepValue"]?.number,
                    defaultValue: current?.number ?? variant["default"]?.number
                ))
            case "segment":
                value = .segment(.init(
                    options: variant["options"]?.strings ?? [],
                    defaultValue: current?.number.map(Int.init) ?? variant["default"]?.number.map(Int.init)
                ))
            case "text":
                value = .text(.init(
                    placeholder: variant["placeholder"]?.string,
                    autocapitalizationType: variant["autocapitalizationType"]?.number.map(Int.init),
                    keyboardType: variant["keyboardType"]?.number.map(Int.init),
                    returnKeyType: variant["returnKeyType"]?.number.map(Int.init),
                    autocorrectionDisabled: variant["autocorrectionDisabled"]?.bool ?? false,
                    secure: variant["secure"]?.bool ?? false,
                    defaultValue: current?.string ?? variant["default"]?.string
                ))
            case "editable-list":
                value = .editableList(.init(
                    lineLimit: variant["lineLimit"]?.number.map(Int.init),
                    inline: variant["inline"]?.bool ?? false,
                    placeholder: variant["placeholder"]?.string,
                    defaultValue: current?.strings ?? variant["default"]?.strings
                ))
            case "picker":
                value = .picker(.init(
                    values: variant["values"]?.strings ?? [],
                    titles: variant["titles"]?.strings,
                    defaultValue: current?.string ?? variant["default"]?.string
                ))
            case "link":
                guard let url = variant["url"]?.string else { return nil }
                value = .link(.init(url: url, external: variant["external"]?.bool))
            default:
                return nil
        }
        return .init(
            key: key,
            title: item.title ?? item.key,
            notification: "server_setting",
            refreshes: ["content", "listings", "filters"],
            value: value
        )
    }

    // write changed server settings back, global and per source
    func pushServerSettings() async {
        var globalBody: [String: SumidokuJSONValue] = [:]
        var perSource: [Int: [String: SumidokuJSONValue]] = [:]
        for (key, tracked) in trackedSettings {
            guard let value = SumidokuJSONValue.fromDefaults(key: tracked.defaultsKey, kind: tracked.kind),
                  value != tracked.lastValue
            else {
                continue
            }
            if let sourceId = tracked.sourceId {
                perSource[sourceId, default: [:]][tracked.serverKey] = value
            } else {
                globalBody[tracked.serverKey] = value
            }
            trackedSettings[key]?.lastValue = value
        }
        if !globalBody.isEmpty {
            _ = try? await helper.requestData(path: "api/v1/settings", method: "PUT", body: globalBody)
        }
        for (sourceId, body) in perSource {
            _ = try? await helper.requestData(
                path: "api/v1/sources/\(sourceId)/settings",
                method: "PUT",
                body: body
            )
        }
    }
}
