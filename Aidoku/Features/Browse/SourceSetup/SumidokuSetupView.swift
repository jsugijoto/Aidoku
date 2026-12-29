//
//  SumidokuSetupView.swift
//  Aidoku
//

import SwiftUI

struct SumidokuSetupView: View {
    var body: some View {
        SelfHostedSourceSetupView(
            icon: Image(.sumidoku),
            title: NSLocalizedString("SUMIDOKU_SETUP"),
            sourceName: NSLocalizedString("SUMIDOKU"),
            info: NSLocalizedString("SUMIDOKU_INFO"),
            learnMoreUrl: URL(string: "https://github.com/germondai/sumidoku"),
            sourceKeyPrefix: SumidokuSourceRunner.sourceKeyPrefix,
            useEmail: false,
            placeholderServer: "http://127.0.0.1:3000",
            checkServer: check(server:),
            logIn: logIn(name:server:username:password:),
            apiKeyLogIn: logIn(name:server:apiKey:),
            noLogIn: noLogIn
        )
    }

    private func check(server: String) async -> ServerCheck {
        guard
            let serverUrl = server.urlWithTrailingSlash(),
            let authEnabled = await SumidokuHelper.checkServer(server: serverUrl)
        else {
            return ServerCheck()
        }
        if authEnabled {
            return ServerCheck(canLoginBasic: true, canLoginApiKey: true)
        }
        return ServerCheck(canSkipLogin: true)
    }

    private func noLogIn(name: String, server: URL) async -> Bool {
        await SourceManager.shared.createCustomSource(
            .sumidoku(.init(
                name: name,
                server: server
            ))
        ) != nil
    }

    private func logIn(name: String, server: URL, username: String, password: String) async -> Bool {
        guard let token = await SumidokuHelper.login(server: server, username: username, password: password) else {
            return false
        }
        guard let key = await SourceManager.shared.createCustomSource(
            .sumidoku(.init(
                name: name,
                server: server,
                username: username,
                password: password
            ))
        ) else {
            return false
        }
        UserDefaults.standard.setValue(token, forKey: "\(key).token")
        return true
    }

    private func logIn(name: String, server: URL, apiKey: String) async -> Bool {
        guard await SumidokuHelper.checkApiKey(server: server, apiKey: apiKey) else {
            return false
        }
        guard let key = await SourceManager.shared.createCustomSource(
            .sumidoku(.init(
                name: name,
                server: server
            ))
        ) else {
            return false
        }
        UserDefaults.standard.setValue(apiKey, forKey: "\(key).apiKey")
        return true
    }
}
