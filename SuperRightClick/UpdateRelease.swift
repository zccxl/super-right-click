import Foundation

/// GitHub's stable release and the update.json attachment use the same fields.
struct UpdateRelease: Codable, Equatable {
    let tagName: String
    let body: String?
    let draft: Bool
    let prerelease: Bool

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case body, draft, prerelease
    }

    static let releases = URL(string: "https://github.com/zccxl/super-right-click/releases")!

    var version: String {
        tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
    }

    var page: URL {
        Self.releases.appendingPathComponent("tag").appendingPathComponent(tagName)
    }

    private static func components(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard part.utf8.allSatisfy({ (48...57).contains($0) }),
                  let value = Int(part), String(value) == part else { return nil }
            numbers.append(value)
        }
        return numbers
    }

    func isNewer(than installed: String) throws -> Bool {
        guard !draft, !prerelease, let latest = Self.components(version),
              let current = Self.components(installed) else {
            throw URLError(.cannotParseResponse)
        }
        return current.lexicographicallyPrecedes(latest)
    }

    /// A failed or cancelled background attempt also consumes its daily slot.
    static func nextCheck(after lastAttempt: Date?, now: Date) -> Date {
        guard let lastAttempt, lastAttempt <= now else { return now }
        return max(now, lastAttempt.addingTimeInterval(24 * 60 * 60))
    }

    static func fetch() async throws -> UpdateRelease {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 18
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        // Public GitHub API quotas can be exhausted on shared networks.
        let attachment = releases.appendingPathComponent("latest/download/update.json")
        let api = URL(string: "https://api.github.com/repos/zccxl/super-right-click/releases/latest")!
        do {
            return try await request(api, session: session)
        } catch {
            try Task.checkCancellation()
            return try await request(attachment, session: session)
        }
    }

    private static func request(_ url: URL, session: URLSession) async throws -> UpdateRelease {
        var request = URLRequest(url: url)
        request.setValue("SuperRightClick", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", data.count <= 512 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}
