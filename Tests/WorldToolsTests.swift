import CoreLocation
import Foundation
import Testing
@testable import Talkative

/// Stands in for the web: plays back queued bodies and records the URLs asked for.
private final class StubWeb: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [(status: Int, body: String)]
    private var recorded: [URL] = []

    init(_ responses: [(status: Int, body: String)]) {
        queue = responses
    }

    var urls: [String] { lock.withLock { recorded.map(\.absoluteString) } }

    var transport: LLMTransport.Open {
        { [self] request in
            let next = lock.withLock {
                recorded.append(request.url!)
                return queue.isEmpty ? (status: 500, body: "") : queue.removeFirst()
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: nil)!
            return (pieces(of: Data(next.body.utf8), size: 64), response)
        }
    }
}

@Suite("World tools")
@MainActor
struct WorldToolsTests {
    /// Wednesday 23 December 2026, 14:05:09 UTC.
    nonisolated static let noon = Date(timeIntervalSince1970: 1_798_034_709)
    nonisolated static let london = CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: 51.5074, longitude: -0.1278), altitude: 10,
        horizontalAccuracy: 35, verticalAccuracy: 10, timestamp: noon)

    /// Tools with a fixed clock in London, a device in London, and the given web replies.
    private func tools(_ web: StubWeb = StubWeb([]), locale: String = "en_GB") -> WorldTools {
        var tools = WorldTools()
        tools.now = { Self.noon }
        tools.timeZone = TimeZone(identifier: "Europe/London")!
        tools.locale = Locale(identifier: locale)
        tools.locate = { Self.london }
        tools.describe = { _ in PlaceName(locality: "London", country: "United Kingdom", summary: "London, United Kingdom") }
        tools.transport = web.transport
        tools.retryDelays = []
        return tools
    }

    private func message(_ body: () async throws -> JSONValue) async -> String? {
        do {
            _ = try await body()
            return nil
        } catch {
            return (error as? ToolError)?.message
        }
    }

    // MARK: Definitions

    @Test("The four world tools are defined, each with an object schema")
    func definitions() {
        #expect(WorldTools.definitions.map(\.name) == ["get_date_time", "get_location", "get_weather", "get_news"])
        for tool in WorldTools.definitions {
            #expect(!tool.description.isEmpty)
            #expect(tool.inputSchema["type"] == "object")
        }
    }

    // MARK: Date and time

    @Test("The date and time come from the clock, in the device's zone")
    func dateTime() async throws {
        let result = try await tools().call("get_date_time", arguments: [:])
        #expect(result["date_time"] == "2026-12-23T14:05:09+00:00")
        #expect(result["weekday"] == "Wednesday")
        #expect(result["time_zone"] == "Europe/London")
        #expect(result["utc_offset"] == "+00:00")
        #expect(result["date"]?.stringValue?.contains("23 December 2026") == true)
        #expect(result["time"] == "14:05")
    }

    @Test("Another time zone can be asked for")
    func otherZone() async throws {
        let result = try await tools().call("get_date_time", arguments: ["time_zone": "Asia/Tokyo"])
        #expect(result["date_time"] == "2026-12-23T23:05:09+09:00")
        #expect(result["utc_offset"] == "+09:00")
        let west = try await tools().call("get_date_time", arguments: ["time_zone": "America/New_York"])
        #expect(west["date_time"] == "2026-12-23T09:05:09-05:00")
    }

    @Test("An unknown time zone is refused")
    func badZone() async {
        let text = await message { try await tools().call("get_date_time", arguments: ["time_zone": "Narnia/Lantern"]) }
        #expect(text?.contains("Narnia/Lantern") == true)
    }

    // MARK: Location

    @Test("The location is rounded to about a kilometre and named")
    func location() async throws {
        let result = try await tools().call("get_location", arguments: [:])
        #expect(result["latitude"] == 51.51)
        #expect(result["longitude"] == -0.13)
        #expect(result["accuracy_metres"] == 35)
        #expect(result["place"] == "London, United Kingdom")
        #expect(result["locality"] == "London")
        #expect(result["country"] == "United Kingdom")
        #expect(result["as_of"] == "2026-12-23T14:05:09+00:00")
    }

    @Test("A location that cannot be named still gives coordinates")
    func unnamedLocation() async throws {
        var tools = tools()
        tools.describe = { _ in nil }
        let result = try await tools.call("get_location", arguments: [:])
        #expect(result["latitude"] == 51.51)
        #expect(result["place"] == nil)
    }

    @Test("Refused or missing location is an error, not a guess", arguments: [
        LocationError.denied, .restricted, .unavailable, .timedOut,
    ])
    func locationFailure(error: LocationError) async {
        var tools = tools()
        tools.locate = { throw error }
        let text = await message { try await tools.call("get_location", arguments: [:]) }
        #expect(text == error.errorDescription)
    }

    // MARK: Weather

    static let forecast = """
        {"latitude":51.5,"longitude":-0.12,"timezone":"Europe/London","timezone_abbreviation":"GMT",
         "current_units":{"time":"iso8601","temperature_2m":"°C","apparent_temperature":"°C","relative_humidity_2m":"%",
           "precipitation":"mm","weather_code":"wmo code","cloud_cover":"%","wind_speed_10m":"mp/h","wind_direction_10m":"°",
           "wind_gusts_10m":"mp/h","is_day":""},
         "current":{"time":"2026-12-23T14:00","temperature_2m":7.2,"apparent_temperature":4.1,"relative_humidity_2m":85,
           "precipitation":0.0,"weather_code":3,"cloud_cover":100,"wind_speed_10m":12.3,"wind_direction_10m":225,
           "wind_gusts_10m":25.0,"is_day":1},
         "daily_units":{"time":"iso8601","temperature_2m_max":"°C","temperature_2m_min":"°C","precipitation_probability_max":"%",
           "precipitation_sum":"mm"},
         "daily":{"time":["2026-12-23","2026-12-24","2026-12-25"],"weather_code":[3,61,0],
           "temperature_2m_max":[8.1,9.0,6.5],"temperature_2m_min":[3.2,5.5,1.0],
           "precipitation_probability_max":[10,80,0],"precipitation_sum":[0.0,4.2,0.0],
           "sunrise":["2026-12-23T08:04","2026-12-24T08:05","2026-12-25T08:05"],
           "sunset":["2026-12-23T15:54","2026-12-24T15:55","2026-12-25T15:56"]}}
        """

    @Test("The weather for where the device is, in the user's units")
    func weatherHere() async throws {
        let web = StubWeb([(200, Self.forecast)])
        let result = try await tools(web).call("get_weather", arguments: [:])
        #expect(result["place"] == "London, United Kingdom")
        #expect(result["source"] == "Open-Meteo")
        #expect(result["observed_at"] == "2026-12-23T14:00")
        #expect(result["current"]?["conditions"] == "Overcast")
        #expect(result["current"]?["temperature"] == 7.2)
        #expect(result["current"]?["feels_like"] == 4.1)
        #expect(result["current"]?["wind_direction"] == "SW")
        #expect(result["current"]?["is_daytime"] == true)
        #expect(result["units"] == ["temperature": "°C", "wind_speed": "mp/h", "precipitation": "mm"])
        #expect(result["daily"]?.arrayValue?.count == 3)
        #expect(result["daily"]?.arrayValue?[1]["conditions"] == "Light rain")
        #expect(result["daily"]?.arrayValue?[1]["precipitation_chance_percent"] == 80)
        #expect(result["daily"]?.arrayValue?[2]["high"] == 6.5)
        // Asked for at the device's coordinates, in British units.
        let url = try #require(web.urls.first)
        #expect(url.hasPrefix("https://api.open-meteo.com/v1/forecast?"))
        #expect(url.contains("latitude=51.5074"))
        #expect(url.contains("temperature_unit=celsius"))
        #expect(url.contains("wind_speed_unit=mph"))
        #expect(url.contains("precipitation_unit=mm"))
    }

    @Test("Units follow the region", arguments: [
        ("en_US", "fahrenheit", "mph", "inch"), ("de_DE", "celsius", "kmh", "mm"), ("en_GB", "celsius", "mph", "mm"),
    ])
    func weatherUnits(locale: String, temperature: String, wind: String, rain: String) async throws {
        let web = StubWeb([(200, Self.forecast)])
        _ = try await tools(web, locale: locale).call("get_weather", arguments: [:])
        let url = try #require(web.urls.first)
        #expect(url.contains("temperature_unit=\(temperature)"))
        #expect(url.contains("wind_speed_unit=\(wind)"))
        #expect(url.contains("precipitation_unit=\(rain)"))
    }

    @Test("A named place is looked up first")
    func weatherAtPlace() async throws {
        let lookup = #"{"results":[{"name":"Paris","latitude":48.85341,"longitude":2.3488,"country":"France","admin1":"Île-de-France"}]}"#
        let web = StubWeb([(200, lookup), (200, Self.forecast)])
        let result = try await tools(web).call("get_weather", arguments: ["place": "Paris"])
        #expect(result["place"] == "Paris, Île-de-France, France")
        #expect(web.urls.count == 2)
        #expect(web.urls[0].hasPrefix("https://geocoding-api.open-meteo.com/v1/search?name=Paris&"))
        #expect(web.urls[1].contains("latitude=48.8534"))
    }

    @Test("Coordinates are used as given")
    func weatherAtCoordinates() async throws {
        let web = StubWeb([(200, Self.forecast)])
        let result = try await tools(web).call("get_weather", arguments: ["latitude": -33.87, "longitude": 151.21])
        #expect(result["place"] == nil)
        #expect(web.urls.first?.contains("latitude=-33.8700&longitude=151.2100") == true)
    }

    @Test("Weather failures are errors, not guesses", arguments: [
        ([:] as JSONValue, [(400, #"{"error":true,"reason":"Latitude must be in range"}"#)], "Latitude must be in range"),
        ([:], [(500, "")], "HTTP 500"),
        ([:], [(200, "not json")], "could not read"),
        (["place": "Nowhereville"], [(200, #"{"generationtime_ms":0.5}"#)], "No place called \"Nowhereville\""),
        (["latitude": 51.5], [], "both"),
        (["latitude": 91, "longitude": 0], [], "-90 to 90"),
    ] as [(JSONValue, [(Int, String)], String)])
    func weatherFailure(arguments: JSONValue, responses: [(Int, String)], expected: String) async {
        let web = StubWeb(responses.map { (status: $0.0, body: $0.1) })
        let text = await message { try await tools(web).call("get_weather", arguments: arguments) }
        #expect(text?.contains(expected) == true, "\(String(describing: text))")
    }

    @Test("Weather for here needs the location, and says so when it is refused")
    func weatherWithoutLocation() async {
        var tools = tools(StubWeb([(200, Self.forecast)]))
        tools.locate = { throw LocationError.denied }
        let text = await message { try await tools.call("get_weather", arguments: [:]) }
        #expect(text?.contains(LocationError.denied.errorDescription!) == true)
    }

    // MARK: News

    static let feed = """
        <?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>Top stories - Google News</title>
        <item><title>Parliament votes on the budget - BBC News</title><link>https://news.google.com/rss/articles/1</link>
        <pubDate>Wed, 23 Dec 2026 12:05:09 GMT</pubDate><source url="https://www.bbc.co.uk">BBC News</source>
        <description>&lt;a href="…"&gt;Parliament votes&lt;/a&gt;</description></item>
        <item><title><![CDATA[Storm named for the weekend - The Guardian]]></title><pubDate>Wed, 23 Dec 2026 13:35:09 GMT</pubDate>
        <source url="https://www.theguardian.com">The Guardian</source></item>
        <item><title>Untitled source</title><pubDate>not a date</pubDate></item>
        </channel></rss>
        """

    @Test("Headlines come with their publisher and age, in the user's language and region")
    func news() async throws {
        let web = StubWeb([(200, Self.feed)])
        let result = try await tools(web).call("get_news", arguments: [:])
        #expect(result["source"] == "Google News")
        #expect(result["topic"] == "top stories")
        #expect(result["fetched_at"] == "2026-12-23T14:05:09+00:00")
        let headlines = try #require(result["headlines"]?.arrayValue)
        #expect(headlines.count == 3)
        #expect(headlines[0]["title"] == "Parliament votes on the budget")
        #expect(headlines[0]["publisher"] == "BBC News")
        #expect(headlines[0]["published"] == "2026-12-23T12:05:09+00:00")
        #expect(headlines[0]["minutes_ago"] == 120)
        #expect(headlines[1]["title"] == "Storm named for the weekend")
        #expect(headlines[1]["minutes_ago"] == 30)
        #expect(headlines[2] == ["title": "Untitled source"])
        #expect(web.urls == ["https://news.google.com/rss?hl=en-GB&gl=GB&ceid=GB:en"])
    }

    @Test("A topic becomes a search, and count limits the headlines")
    func newsAboutTopic() async throws {
        let web = StubWeb([(200, Self.feed)])
        let result = try await tools(web, locale: "fr_FR").call("get_news", arguments: ["topic": "Tour de France", "count": 1])
        #expect(result["topic"] == "Tour de France")
        #expect(result["headlines"]?.arrayValue?.count == 1)
        #expect(web.urls == ["https://news.google.com/rss/search?q=Tour%20de%20France&hl=fr-FR&gl=FR&ceid=FR:fr"])
    }

    @Test("News failures are errors, not guesses", arguments: [
        ([:] as JSONValue, [(503, "")], "HTTP 503"),
        ([:], [(200, "<rss><channel></channel></rss>")], "no headlines"),
        (["topic": "unicorns"], [(200, "<rss><channel></channel></rss>")], "unicorns"),
        (["count": 0], [], "1 to 10"),
        (["count": 2.5], [], "whole number"),
    ] as [(JSONValue, [(Int, String)], String)])
    func newsFailure(arguments: JSONValue, responses: [(Int, String)], expected: String) async {
        let web = StubWeb(responses.map { (status: $0.0, body: $0.1) })
        let text = await message { try await tools(web).call("get_news", arguments: arguments) }
        #expect(text?.contains(expected) == true, "\(String(describing: text))")
    }

    @Test("Network failures name the service")
    func unreachable() async {
        var tools = tools()
        tools.transport = { _ in throw URLError(.notConnectedToInternet) }
        let weather = await message { try await tools.call("get_weather", arguments: ["latitude": 0, "longitude": 0]) }
        #expect(weather?.hasPrefix("The weather service could not be reached") == true)
        let news = await message { try await tools.call("get_news", arguments: [:]) }
        #expect(news?.hasPrefix("The news service could not be reached") == true)
    }

    @Test("Weather codes and wind directions read as words")
    func words() {
        #expect(WorldTools.conditions(code: 0) == "Clear sky")
        #expect(WorldTools.conditions(code: 95) == "Thunderstorm")
        #expect(WorldTools.conditions(code: 42) == "Unknown conditions (code 42)")
        #expect(WorldTools.conditions(code: nil) == "Unknown conditions")
        #expect(WorldTools.compassPoint(degrees: 0) == "N")
        #expect(WorldTools.compassPoint(degrees: 359) == "N")
        #expect(WorldTools.compassPoint(degrees: 90) == "E")
        #expect(WorldTools.compassPoint(degrees: 200) == "S")
        #expect(WorldTools.compassPoint(degrees: 210) == "SW")
    }

    @Test("An unknown tool is refused")
    func unknownTool() async {
        #expect(await message { try await tools().call("make_coffee", arguments: [:]) } == "Unknown tool: make_coffee")
    }
}
