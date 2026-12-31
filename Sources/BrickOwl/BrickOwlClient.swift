import Foundation

/// https://www.brickowl.com/api_docs — Collection > Lots. No arbitrary routes or request parameters.
public enum BrickOwlClient {
    public enum Failure: Error, Equatable {
        case accessDenied, throttled, unavailable, unsupportedResponse, tooLarge, invalidSelection, invalidRow(Int)
    }

    static let endpoint = URL(string: "https://api.brickowl.com/v1/collection/lots")!
    static let maximumBytes = 32 * 1024 * 1024

    static func request(key: String) throws -> URLRequest {
        guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.accessDenied }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("\(Bundle.main.bundleIdentifier ?? "BrickKit")/BrickOwlCollection-1", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }

    static func configuration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 60
        return configuration
    }

    final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw Failure.unavailable }
        switch http.statusCode {
        case 200:
            guard http.expectedContentLength <= maximumBytes else { throw Failure.tooLarge }
        case 401, 403: throw Failure.accessDenied
        case 429: throw Failure.throttled
        default: throw Failure.unavailable
        }
    }

    public static func collection(key: String) async throws -> BrickOwlCollection {
        let request = try request(key: key)
        let session = URLSession(configuration: configuration())
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects())
            try validate(response)
            var data = Data()
            for try await byte in bytes {
                guard data.count < maximumBytes else { throw Failure.tooLarge }
                data.append(byte)
            }
            try Task.checkCancellation()
            return try BrickOwlCollection.decode(data)
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            // Don't propagate a request, response body or server-provided message to logs or UI.
            throw Failure.unavailable
        }
    }
}
