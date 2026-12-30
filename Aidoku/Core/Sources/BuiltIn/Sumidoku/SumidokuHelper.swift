//
//  SumidokuHelper.swift
//  Aidoku
//

import AidokuRunner
import Foundation

struct SumidokuHelper: Sendable {
    // shared coders: allocating one per request adds up across
    // the dozens of calls a home/search load makes
    static let decoder = JSONDecoder()
    static let encoder = JSONEncoder()

    let sourceKey: String

    func authorize(request: inout URLRequest) {
        if let apiKey = UserDefaults.standard.string(forKey: "\(sourceKey).apiKey"), !apiKey.isEmpty {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        } else if let token = UserDefaults.standard.string(forKey: "\(sourceKey).token"), !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
    }

    func getConfiguredServer() throws(SourceError) -> URL {
        guard let server = UserDefaults.standard.string(forKey: "\(sourceKey).server")?.urlWithTrailingSlash() else {
            throw SourceError.message("NO_SERVER_CONFIGURED")
        }
        return server
    }

    func request<T: Decodable & Sendable>(path: String) async throws -> T {
        try await request(path: path, method: "GET", body: Optional<EmptyBody>.none)
    }

    func request<T: Decodable & Sendable>(path: String, timeout: TimeInterval) async throws -> T {
        let data = try await requestData(
            path: path, method: "GET", body: Optional<EmptyBody>.none, timeout: timeout
        )
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw SourceError.message("INVALID_RESPONSE")
        }
    }

    func request<T: Decodable & Sendable, U: Encodable & Sendable>(
        path: String,
        method: String,
        body: U?,
        timeout: TimeInterval = 30
    ) async throws -> T {
        let data = try await requestData(path: path, method: method, body: body, timeout: timeout)
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw SourceError.message("INVALID_RESPONSE")
        }
    }

    @discardableResult
    func requestData<U: Encodable & Sendable>(
        path: String,
        method: String,
        body: U?,
        timeout: TimeInterval = 30
    ) async throws -> Data {
        guard let url = URL(string: path, relativeTo: try getConfiguredServer()) else {
            throw SourceError.message("INVALID_SERVER_URL")
        }
        var request = URLRequest(url: url)
        // server-side source calls can hang for a full minute
        // (comix waf); don't let one stall the app that long
        request.timeoutInterval = timeout
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        authorize(request: &request)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw SourceError.networkError
        }
        if let httpResponse = response as? HTTPURLResponse, !(200..<300).contains(httpResponse.statusCode) {
            // keep the server's own error message (captcha
            // challenges arrive this way) instead of flattening
            // everything to a status code
            throw SourceError.message(SumidokuCaptcha.serverErrorMessage(
                statusCode: httpResponse.statusCode,
                body: data
            ))
        }
        return data
    }

    struct EmptyBody: Encodable, Sendable {}

    // ndjson streaming: sumidoku forwards a source's partial
    // results as lines while the scrape runs, then a terminal
    // event. yields one line at a time as they arrive
    func streamLines<U: Encodable & Sendable>(
        path: String,
        method: String,
        body: U?,
        timeout: TimeInterval = 120
    ) async throws -> AsyncThrowingStream<Data, Error> {
        guard let url = URL(string: path, relativeTo: try getConfiguredServer()) else {
            throw SourceError.message("INVALID_SERVER_URL")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        request.httpMethod = method
        request.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        authorize(request: &request)

        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch {
            throw SourceError.networkError
        }
        if let httpResponse = response as? HTTPURLResponse, !(200..<300).contains(httpResponse.statusCode) {
            // drain a bounded slice of the error body so the
            // server's message survives, same as requestData
            var body = Data()
            do {
                for try await line in bytes.lines {
                    body.append(Data(line.utf8))
                    if body.count > 8192 {
                        break
                    }
                }
            } catch {
                // fall through with whatever arrived
            }
            throw SourceError.message(SumidokuCaptcha.serverErrorMessage(
                statusCode: httpResponse.statusCode,
                body: body
            ))
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines where !line.isEmpty {
                        continuation.yield(Data(line.utf8))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: SourceError.networkError)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: Server checks / login
extension SumidokuHelper {
    // nil = couldn't reach a sumidoku server, otherwise whether auth is on
    static func checkServer(server: URL) async -> Bool? {
        guard let url = URL(string: "api/v1/auth/status", relativeTo: server) else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard
            let (data, response) = try? await URLSession.shared.data(for: request),
            let httpResponse = response as? HTTPURLResponse,
            (200..<300).contains(httpResponse.statusCode),
            let status = try? Self.decoder.decode(SumidokuAuthStatus.self, from: data)
        else {
            return nil
        }
        return status.enabled
    }

    static func checkApiKey(server: URL, apiKey: String) async -> Bool {
        guard let url = URL(string: "api/v1/sources", relativeTo: server) else {
            return false
        }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard
            let (_, response) = try? await URLSession.shared.data(for: request),
            let httpResponse = response as? HTTPURLResponse
        else {
            return false
        }
        return (200..<300).contains(httpResponse.statusCode)
    }

    static func login(server: URL, username: String, password: String) async -> String? {
        guard let url = URL(string: "api/v1/auth/login", relativeTo: server) else {
            return nil
        }
        struct Payload: Encodable {
            let username: String
            let password: String
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try? Self.encoder.encode(Payload(username: username, password: password))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard
            let (data, response) = try? await URLSession.shared.data(for: request),
            let httpResponse = response as? HTTPURLResponse,
            (200..<300).contains(httpResponse.statusCode),
            let login = try? Self.decoder.decode(SumidokuLoginResponse.self, from: data)
        else {
            return nil
        }
        return login.token
    }
}
