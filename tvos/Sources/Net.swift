import Foundation

enum Net {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60          // seconds without data
        c.timeoutIntervalForResource = 900        // whole download: huge movie lists can take minutes
        c.httpAdditionalHeaders = ["User-Agent": "LumoraTV/1.0 (AppleTV)"]
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    static func data(_ url: URL) async throws -> Data {
        let (data, resp) = try await session.data(from: url)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 {
            throw AppError(h.statusCode == 401 || h.statusCode == 403 ? "The provider refused the login (\(h.statusCode))" : "Provider error \(h.statusCode)")
        }
        return data
    }

    static func text(_ s: String) async throws -> String {
        guard let url = URL(string: s.trimmingCharacters(in: .whitespaces)) else { throw AppError("That link isn't valid") }
        return String(decoding: try await data(url), as: UTF8.self)
    }
}
