//
//  SumidokuCaptchaPrompt.swift
//  Aidoku
//
//  auto-prompt for server-source captcha/waf challenges: when a
//  fetch fails with a captcha error, present that source's web
//  login (the same webview as source settings, e.g. comix verify
//  captcha) right away instead of making the user dig through
//  settings, then let the caller retry the fetch once
//

import AidokuRunner
import Foundation
import SwiftUI
import UIKit

enum SumidokuCaptcha {
    // MARK: Detection

    // is this server error message a captcha/waf challenge the
    // user can solve in a webview? deliberately narrower than
    // "verify" alone, which also shows up in account errors
    static func isCaptchaMessage(_ message: String) -> Bool {
        let text = message.lowercased()
        let strong = [
            "captcha", "cloudflare", "waf_pass", "waf challenge",
            "challenge page", "just a moment", "are you human",
            "are you a robot", "human verification", "bot detection",
            "verify you are human", "verification required",
            "verification needed"
        ]
        if strong.contains(where: { text.contains($0) }) {
            return true
        }
        // standalone waf token, not a substring of some other word
        let tokens = text.components(separatedBy: CharacterSet.alphanumerics.inverted)
        if tokens.contains("waf") {
            return true
        }
        if text.contains("verify") {
            return ["human", "yourself", "identity", "challenge", "browser"]
                .contains { text.contains($0) }
        }
        return false
    }

    static func isCaptchaError(_ error: Error) -> Bool {
        guard let sourceError = error as? SourceError,
              case let .message(string) = sourceError
        else {
            return false
        }
        return isCaptchaMessage(string)
    }

    private static func isCaptchaCode(_ code: String) -> Bool {
        let text = code.lowercased()
        return text.contains("captcha") || text.contains("cloudflare")
            || text == "waf" || text.hasPrefix("waf_") || text.hasPrefix("waf-")
    }

    // MARK: Server error bodies

    // turn a non-2xx sumidoku response into the error message to
    // throw. the server's own message wins when it sends one
    // (that's where captcha_required and friends live); the old
    // NOT_LOGGED_IN / SERVER_ERROR_<code> strings stay for auth
    // failures and empty or html bodies, so nothing that matched
    // on them changes
    static func serverErrorMessage(statusCode: Int, body: Data) -> String {
        var message: String?
        var code: String?
        if let object = try? JSONSerialization.jsonObject(with: body),
           let dict = object as? [String: Any] {
            message = firstString(in: dict, keys: ["message", "detail", "title"])
            code = firstString(in: dict, keys: ["key", "code"])
            if let error = dict["error"] as? String {
                message = message ?? error
            } else if let error = dict["error"] as? [String: Any] {
                message = message ?? firstString(in: error, keys: ["message", "detail", "title"])
                code = code ?? firstString(in: error, keys: ["key", "code"])
            }
        }
        if let message, !message.isEmpty {
            if isCaptchaMessage(message) {
                return message
            }
            if let code, isCaptchaCode(code) {
                // keep the machine-readable reason visible to
                // detection even when the prose doesn't mention it
                return "\(message) (\(code))"
            }
            if statusCode == 401 || statusCode == 403 {
                return "NOT_LOGGED_IN"
            }
            return message
        }
        if let code, isCaptchaCode(code) {
            return "Captcha verification required (\(code))"
        }
        let text = String(data: body, encoding: .utf8)?
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ") ?? ""
        if isCaptchaMessage(text) {
            // an html challenge page: don't dump markup on the user
            return text.hasPrefix("<")
                ? "Captcha verification required. Please verify in the source settings."
                : String(text.prefix(300))
        }
        if statusCode == 401 || statusCode == 403 {
            return "NOT_LOGGED_IN"
        }
        if !text.isEmpty && !text.hasPrefix("<") {
            return String(text.prefix(300))
        }
        return "SERVER_ERROR_\(statusCode)"
    }

    // streamed register errors carry a code next to the message;
    // same treatment as http error bodies
    static func streamErrorMessage(code: String?, message: String?) -> String {
        if let message, !message.isEmpty {
            if !isCaptchaMessage(message), let code, isCaptchaCode(code) {
                return "\(message) (\(code))"
            }
            return message
        }
        if let code, isCaptchaCode(code) {
            return "Captcha verification required (\(code))"
        }
        return code ?? "SERVER_ERROR"
    }

    private static func firstString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    // MARK: Web login item

    struct WebLoginItem: Sendable, Equatable {
        let key: String // server-side setting key, e.g. "verify"
        let title: String
        let url: URL
        let logoutTitle: String?
        let localStorageKeys: [String]
    }

    // find the web login to prompt with in a source's settings
    // doc, generically for any sumidoku source. captcha/verify
    // items win over plain account logins when both exist
    static func webLoginItem(from doc: SumidokuSourceSettingsDoc) -> WebLoginItem? {
        var found: [WebLoginItem] = []
        collectWebLogins(from: doc.settings, into: &found)
        return found.first { item in
            let text = "\(item.key) \(item.title)".lowercased()
            return text.contains("captcha") || text.contains("verify") || text.contains("waf")
        } ?? found.first
    }

    private static func collectWebLogins(
        from items: [SumidokuSettingItem],
        into found: inout [WebLoginItem]
    ) {
        for item in items {
            let variant = item.value?.values.first?.object ?? [:]
            switch item.type {
                case "group", "page":
                    // login items nest inside groups (comix's verify
                    // sits in one), same decoding convertSetting does
                    guard let rawItems = variant["items"], case let .array(raw) = rawItems else {
                        continue
                    }
                    let children = raw.compactMap { rawItem -> SumidokuSettingItem? in
                        guard let data = try? JSONEncoder().encode(rawItem) else { return nil }
                        return try? JSONDecoder().decode(SumidokuSettingItem.self, from: data)
                    }
                    collectWebLogins(from: children, into: &found)
                case "login":
                    guard variant["method"]?.string == "web",
                          let urlString = variant["url"]?.string,
                          let url = URL(string: urlString)
                    else {
                        continue
                    }
                    found.append(.init(
                        key: item.key,
                        title: item.title ?? item.key,
                        url: url,
                        logoutTitle: variant["logout_title"]?.string,
                        localStorageKeys: variant["local_storage_keys"]?.strings ?? []
                    ))
                default:
                    continue
            }
        }
    }
}

// presents the web-login sheet and suspends the caller until the
// user solves it or cancels. one prompt at a time: concurrent
// fetches for the same source (reader load + preload) wait for
// the open prompt and share its outcome, fetches for another
// source queue behind it
@MainActor
final class SumidokuCaptchaPrompt {
    static let shared = SumidokuCaptchaPrompt()

    // after a cancel, don't nag again for a while; after a solve
    // whose retry still hit the challenge, back off too instead
    // of looping sheets
    static let cancelCooldown: TimeInterval = 10 * 60
    static let retryCooldown: TimeInterval = 5 * 60
    // a fetch that fails right after a solve shares that solve
    // instead of presenting a second sheet back to back
    static let solvedReuseWindow: TimeInterval = 30

    private var presentingKey: String?
    private var lastFinished: (key: String, solved: Bool, at: Date)?
    private var cooldownUntil: [String: Date] = [:]
    private var continuation: CheckedContinuation<Bool, Never>?
    private var host: UIViewController?
    private var handler: (@Sendable ([String: String]) async -> Bool)?
    private var latestCookies: [String: String] = [:]
    private var attemptedCookies: [String: String]?
    private var handling = false
    private var finished = true

    nonisolated static func isCoolingDown(until: Date?, now: Date = Date()) -> Bool {
        guard let until else { return false }
        return until > now
    }

    func noteRetryFailed(key: String) {
        cooldownUntil[key] = Date().addingTimeInterval(Self.retryCooldown)
    }

    // true = solved (or just solved by a concurrent prompt), the
    // caller should retry its fetch once. false = cancelled,
    // cooling down, or nowhere to present; throw the original
    // error. handler forwards captured cookies to sumidoku and
    // reports whether the server accepted them
    func prompt(
        key: String,
        sourceKey: String,
        item: SumidokuCaptcha.WebLoginItem,
        handler: @escaping @Sendable ([String: String]) async -> Bool
    ) async -> Bool {
        while true {
            if Task.isCancelled {
                return false
            }
            if Self.isCoolingDown(until: cooldownUntil[key]) {
                return false
            }
            if let last = lastFinished, last.key == key, last.solved,
               Date().timeIntervalSince(last.at) < Self.solvedReuseWindow {
                return true
            }
            if presentingKey == nil {
                break
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        // background fetches (downloads, library updates) never
        // pop a sheet; the next foreground fetch prompts instead
        guard UIApplication.shared.applicationState == .active,
              let top = UIApplication.shared.appDelegate?.topViewController,
              top.presentedViewController == nil,
              top.view.window != nil, !top.isBeingDismissed, !top.isBeingPresented
        else {
            return false
        }
        presentingKey = key
        finished = false
        self.handler = handler
        latestCookies = [:]
        attemptedCookies = nil
        handling = false
        return await withCheckedContinuation { continuation in
            self.continuation = continuation
            let view = SumidokuCaptchaSheet(
                item: item,
                sourceKey: sourceKey,
                onCookies: { [weak self] cookies in self?.cookiesChanged(cookies) },
                onCancel: { [weak self] in self?.finish(solved: false) }
            )
            let host = UIHostingController(rootView: view)
            // cancel is the close button, like the settings sheet;
            // no swipe-dismiss to race the continuation
            host.isModalInPresentation = true
            self.host = host
            top.present(host, animated: true)
            // if presentation silently failed (mid-transition
            // presenter), don't suspend the caller forever
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, !finished, host.presentingViewController == nil else { return }
                finish(solved: false, cooldown: false)
            }
        }
    }

    // cookie changes fire for every cookie the page sets; forward
    // each new set until the server accepts one. sets that land
    // while a forward is in flight are tried next, so the fresh
    // waf_pass can't be skipped over
    private func cookiesChanged(_ cookies: [String: String]) {
        latestCookies = cookies
        guard !handling, !finished, let handler else { return }
        handling = true
        Task { @MainActor in
            while !finished, attemptedCookies != latestCookies {
                attemptedCookies = latestCookies
                if await handler(attemptedCookies ?? [:]) {
                    finish(solved: true)
                    break
                }
            }
            handling = false
        }
    }

    private func finish(solved: Bool, cooldown: Bool = true) {
        guard !finished else { return }
        finished = true
        if let key = presentingKey {
            lastFinished = (key, solved, Date())
            if !solved && cooldown {
                cooldownUntil[key] = Date().addingTimeInterval(Self.cancelCooldown)
            }
        }
        presentingKey = nil
        handler = nil
        host?.dismiss(animated: true)
        host = nil
        continuation?.resume(returning: solved)
        continuation = nil
    }
}

// the settings web-login sheet, reused shape: same WebView (and
// per-source cookie store) as SettingView's loginWebSheetView
private struct SumidokuCaptchaSheet: View {
    let item: SumidokuCaptcha.WebLoginItem
    let sourceKey: String
    let onCookies: @MainActor ([String: String]) -> Void
    let onCancel: @MainActor () -> Void

    @State private var cookies: [String: String] = [:]
    @State private var localStorage: [String: String] = [:]
    @State private var reload = false

    var body: some View {
        PlatformNavigationStack {
            WebView(
                item.url,
                key: sourceKey,
                localStorageKeys: item.localStorageKeys,
                cookies: $cookies,
                localStorage: $localStorage,
                reloadToggle: $reload
            )
            .edgesIgnoringSafeArea(.bottom)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton {
                        onCancel()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        reload = true
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: cookies) { newValue in
                onCookies(newValue)
            }
        }
    }
}
