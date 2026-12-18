import Foundation

/// „Suchen …“ im Reiter „Pakete“ (V2 Aufgabe 11): GitHub-Suche nach Repos mit dem Topic `lotse-pack`, ohne Token, nur auf
/// Klick. Ergebnis nur als Liste (Name, Beschreibung, Sterne); installiert wird erst auf einen weiteren Klick, über
/// `github:<owner>/<repo>`. Ohne Cookies, Cache und Umleitungen auf fremde Hosts.
public struct PackSearch: Sendable {
    public struct Hit: Equatable, Sendable, Identifiable {
        public var id: String { fullName }
        /// `owner/repo`.
        public let fullName: String
        public let description: String
        public let stars: Int
        public var source: String { "github:\(fullName)" }

        public init(fullName: String, description: String, stars: Int) {
            self.fullName = fullName; self.description = description; self.stars = stars
        }
    }

    public struct Failure: Error, Equatable, Sendable {
        public let message: String
    }

    public static let topic = "lotse-pack"
    static let maxHits = 30

    let session: URLSession

    /// `session`: für Tests mit `URLProtocol`-Stub; sonst eine flüchtige Sitzung ohne Cookies und Cache.
    public init(session: URLSession? = nil) {
        if let session { self.session = session } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.httpShouldSetCookies = false
            config.urlCache = nil
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 20
            self.session = URLSession(configuration: config)
        }
    }

    /// `https://api.github.com/search/repositories?q=topic:lotse-pack+<text>&sort=stars&per_page=30`.
    public static func url(for text: String) -> URL {
        var c = URLComponents(string: "https://api.github.com/search/repositories")!
        let words = text.split(whereSeparator: \.isWhitespace).prefix(8).map(String.init)
        c.queryItems = [URLQueryItem(name: "q", value: (["topic:\(topic)"] + words).joined(separator: " ")),
                        URLQueryItem(name: "sort", value: "stars"),
                        URLQueryItem(name: "per_page", value: "\(maxHits)")]
        // `+` statt `%20` wie in der Suche von GitHub; ein `+` im Text wird kodiert.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "%20", with: "+")
        return c.url!
    }

    public func search(_ text: String) async throws(Failure) -> [Hit] {
        var request = URLRequest(url: Self.url(for: String(text.prefix(200))))
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Lotse", forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) } catch {
            throw Failure(message: L("GitHub nicht erreichbar: %@", error.localizedDescription))
        }
        guard let http = response as? HTTPURLResponse, http.url?.host == "api.github.com" else {
            throw Failure(message: L("Unerwartete Antwort von GitHub."))
        }
        if http.statusCode == 403 || http.statusCode == 429 {
            throw Failure(message: L("GitHub begrenzt die Suche ohne Anmeldung. Versuche es in einer Minute noch einmal."))
        }
        guard http.statusCode == 200, data.count <= 2 * 1024 * 1024 else {
            throw Failure(message: L("GitHub antwortet mit Status %lld.", http.statusCode))
        }
        return try Self.parse(data)
    }

    static func parse(_ data: Data) throws(Failure) -> [Hit] {
        guard let items = (try? JSONValue.parse(data))?["items"]?.arrayValue else {
            throw Failure(message: L("Unerwartete Antwort von GitHub."))
        }
        return items.prefix(maxHits).compactMap { item -> Hit? in
            guard let name = item["full_name"]?.stringValue, (try? PackSource.parse("github:" + name)) != nil else { return nil }
            let description = ChangeText.cleaned(item["description"]?.stringValue ?? "")
            let stars = Int(item["stargazers_count"]?.doubleValue ?? 0)
            return Hit(fullName: name, description: String(description.prefix(300)), stars: stars)
        }
    }
}
