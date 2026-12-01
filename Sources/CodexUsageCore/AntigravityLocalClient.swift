import Foundation
import Darwin

/// Uses the running application's authenticated session, not its expired Keychain copy.
public struct AntigravityLocalClient: RateLimitFetching, Sendable {
    private let directory: URL
    private let transport: GeminiUsageClient.Transport

    public init(
        directory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/daemon"),
        transport: @escaping GeminiUsageClient.Transport = Self.liveTransport
    ) {
        self.directory = directory
        self.transport = transport
    }

    public func fetchRateLimits() async throws -> RateLimitSnapshot {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("hub_") && $0.pathExtension == "json" }
        for file in files {
            guard let data = try? Data(contentsOf: file),
                  let connection = try? JSONDecoder().decode(Connection.self, from: data),
                  connection.pid > 0, kill(connection.pid, 0) == 0,
                  (1...65535).contains(connection.httpPort), !connection.csrfToken.isEmpty
            else { continue }
            var request = URLRequest(url: URL(string:
                "http://127.0.0.1:\(connection.httpPort)/exa.language_server_pb.LanguageServerService/RetrieveUserQuotaSummary")!)
            request.httpMethod = "POST"
            request.timeoutInterval = 5
            request.httpBody = Data("{}".utf8)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(connection.csrfToken, forHTTPHeaderField: "x-codeium-csrf-token")
            let (body, response) = try await transport(request)
            guard response.statusCode == 200 else { throw GeminiUsageError.httpStatus(response.statusCode) }
            guard let root = try JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let summary = root["response"] as? [String: Any]
            else { throw GeminiUsageError.invalidResponse }
            return try GeminiUsageClient().decodeSnapshot(from: summary)
        }
        throw GeminiUsageError.noCredentials
    }

    private struct Connection: Decodable {
        let pid: Int32
        let httpPort: Int
        let csrfToken: String
    }

    public static func liveTransport(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForResource = 6
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw GeminiUsageError.invalidResponse }
        return (data, http)
    }
}
