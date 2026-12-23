import CoreLocation
import Foundation

/// Tools that look outside the app: the clock, where the device is, the weather there and the
/// news. The model has no other way of knowing any of these (see README, "MCP tools").
///
/// Each tool returns what it found or throws a `ToolError` saying why it could not, so that the
/// model has nothing to fill a gap with but the truth. Nothing is estimated or remembered.
@MainActor
struct WorldTools: Toolbox {
    /// The clock. Tests fix it.
    var now: @Sendable () -> Date = { Date() }
    var timeZone = TimeZone.current
    /// Decides the language of dates and news, and the units of the weather.
    var locale = Locale.current
    /// Finds the device. Tests supply a stand-in.
    var locate: @MainActor @Sendable () async throws -> CLLocation = DeviceLocation.current
    /// Names the place at a location, if it can be named. Tests supply a stand-in.
    var describe: @MainActor @Sendable (CLLocation) async -> PlaceName? = DeviceLocation.name
    var transport: LLMTransport.Open = LLMTransport.urlSession
    /// Waits before each retry of a request a service says it is too busy for.
    var retryDelays: [Duration] = [.seconds(1)]

    static let weatherEndpoint = URL(string: "https://api.open-meteo.com/v1/forecast")!
    static let geocodingEndpoint = URL(string: "https://geocoding-api.open-meteo.com/v1/search")!
    static let newsEndpoint = URL(string: "https://news.google.com/rss")!
    /// How many headlines a request may ask for, and how many it gets when it does not say.
    static let headlineRange = 1...10
    static let defaultHeadlines = 5

    var definitions: [MCPTool] { Self.definitions }

    static let definitions: [MCPTool] = [
        MCPTool(
            name: "get_date_time",
            description: """
                The current date and time by the device's clock, in the device's time zone or in \
                `time_zone` if given. Call this whenever the date, the day of the week, the time, or \
                how long until or since something comes up: you do not otherwise know it.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "time_zone": [
                        "type": "string",
                        "description": "An IANA time zone such as \"Europe/Paris\" or \"America/New_York\". Leave out for the device's own.",
                    ]
                ],
                "additionalProperties": false,
            ]),
        MCPTool(
            name: "get_location",
            description: """
                Where the device is, if the user allows it: coordinates to about a kilometre and, \
                when known, the town and country. The system asks the user for permission the \
                first time. Call this only when the user asks something that needs their location.
                """,
            inputSchema: ["type": "object", "properties": [:], "additionalProperties": false]),
        MCPTool(
            name: "get_weather",
            description: """
                The current weather and a three-day outlook from Open-Meteo: for a named `place`, \
                for `latitude` and `longitude`, or with no arguments for where the device is (which \
                asks the user for location permission). Units follow the user's region and are \
                given in the result.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "place": ["type": "string", "description": "A town or city, with its country if ambiguous."],
                    "latitude": ["type": "number", "minimum": -90, "maximum": 90],
                    "longitude": ["type": "number", "minimum": -180, "maximum": 180],
                ],
                "additionalProperties": false,
            ]),
        MCPTool(
            name: "get_news",
            description: """
                The latest news headlines from Google News, in the user's language and region: \
                the top stories, or stories about `topic` if given. Each comes with its publisher \
                and how long ago it was published.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "topic": ["type": "string", "description": "What the stories should be about. Leave out for the top stories."],
                    "count": [
                        "type": "integer", "minimum": .number(Double(headlineRange.lowerBound)),
                        "maximum": .number(Double(headlineRange.upperBound)),
                        "description": .string("How many headlines, normally \(defaultHeadlines)."),
                    ],
                ],
                "additionalProperties": false,
            ]),
    ]

    func call(_ name: String, arguments: JSONValue) async throws -> JSONValue {
        switch name {
        case "get_date_time": return try dateTime(arguments)
        case "get_location": return try await location()
        case "get_weather": return try await weather(arguments)
        case "get_news": return try await news(arguments)
        default: throw ToolError(message: "Unknown tool: \(name)")
        }
    }

    // MARK: - Date and time

    private func dateTime(_ arguments: JSONValue) throws -> JSONValue {
        var zone = timeZone
        if let wanted = arguments["time_zone"]?.stringValue?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
            guard let found = TimeZone(identifier: wanted) else {
                throw ToolError(message: "\"\(wanted)\" is not a time zone identifier. "
                    + "Use an IANA name such as \"Europe/Paris\" or \"America/New_York\".")
            }
            zone = found
        }
        let date = now()
        let style = Date.FormatStyle(locale: locale, timeZone: zone)
        return [
            "date_time": .string(Self.iso8601(date, in: zone)),
            "date": .string(date.formatted(style.weekday(.wide).day().month(.wide).year())),
            "time": .string(date.formatted(style.hour().minute())),
            "weekday": .string(date.formatted(Date.FormatStyle(locale: Locale(identifier: "en_US"), timeZone: zone).weekday(.wide))),
            "time_zone": .string(zone.identifier),
            "time_zone_name": .string(zone.localizedName(for: zone.isDaylightSavingTime(for: date) ? .daylightSaving : .standard, locale: locale) ?? zone.identifier),
            "utc_offset": .string(Self.offset(of: zone, at: date)),
        ]
    }

    /// The date as "2026-12-23T14:05:09+00:00", in the given zone.
    static func iso8601(_ date: Date, in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return formatter.string(from: date)
    }

    private static func offset(of zone: TimeZone, at date: Date) -> String {
        let seconds = zone.secondsFromGMT(for: date)
        let hours = abs(seconds) / 3600, minutes = abs(seconds) % 3600 / 60
        return String(format: "%@%02d:%02d", seconds < 0 ? "-" : "+", hours, minutes)
    }

    // MARK: - Location

    private func location() async throws -> JSONValue {
        let found: CLLocation
        do {
            found = try await locate()
        } catch {
            throw ToolError(message: error.localizedDescription)
        }
        var result: [String: JSONValue] = [
            "latitude": .number(Self.coarse(found.coordinate.latitude)),
            "longitude": .number(Self.coarse(found.coordinate.longitude)),
            "as_of": .string(Self.iso8601(found.timestamp, in: timeZone)),
        ]
        if found.horizontalAccuracy >= 0 {
            result["accuracy_metres"] = .number(found.horizontalAccuracy.rounded())
        }
        if let place = await describe(found) {
            result["place"] = .string(place.summary)
            if let locality = place.locality { result["locality"] = .string(locality) }
            if let country = place.country { result["country"] = .string(country) }
        }
        return .object(result)
    }

    /// Two decimal places: about a kilometre, enough for the weather and the town.
    private static func coarse(_ degrees: Double) -> Double {
        (degrees * 100).rounded() / 100
    }

    // MARK: - Weather

    private func weather(_ arguments: JSONValue) async throws -> JSONValue {
        let latitude = arguments["latitude"]?.numberValue
        let longitude = arguments["longitude"]?.numberValue
        let place = arguments["place"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let coordinate: CLLocationCoordinate2D
        var name: String?
        if let latitude, let longitude {
            guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                throw ToolError(message: "`latitude` must be from -90 to 90 and `longitude` from -180 to 180.")
            }
            coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        } else if latitude != nil || longitude != nil {
            throw ToolError(message: "Give both `latitude` and `longitude`, or neither.")
        } else if !place.isEmpty {
            let found = try await geocode(place)
            coordinate = found.coordinate
            name = found.name
        } else {
            let here: CLLocation
            do {
                here = try await locate()
            } catch {
                throw ToolError(message: "The weather for where the user is needs their location. " + error.localizedDescription)
            }
            coordinate = here.coordinate
            name = await describe(here)?.summary
        }
        let body = try await fetchForecast(at: coordinate)
        return try Self.forecast(from: body, place: name)
    }

    func makeForecastRequest(at coordinate: CLLocationCoordinate2D) -> URLRequest {
        // Units the user is used to: the result names them, so the model reads them out right.
        let system = locale.measurementSystem
        var components = URLComponents(url: Self.weatherEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.4f", coordinate.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.4f", coordinate.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,"
                + "precipitation,weather_code,cloud_cover,wind_speed_10m,wind_direction_10m,wind_gusts_10m,is_day"),
            URLQueryItem(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,"
                + "precipitation_probability_max,precipitation_sum,sunrise,sunset"),
            URLQueryItem(name: "forecast_days", value: "3"),
            URLQueryItem(name: "timezone", value: "auto"),
            URLQueryItem(name: "temperature_unit", value: system == .us ? "fahrenheit" : "celsius"),
            URLQueryItem(name: "wind_speed_unit", value: system == .metric ? "kmh" : "mph"),
            URLQueryItem(name: "precipitation_unit", value: system == .us ? "inch" : "mm"),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        return request
    }

    private func fetchForecast(at coordinate: CLLocationCoordinate2D) async throws -> JSONValue {
        try await json(makeForecastRequest(at: coordinate), from: "The weather service")
    }

    /// The structured result the model reads: what the service said, in plain names.
    static func forecast(from body: JSONValue, place: String?) throws -> JSONValue {
        guard let current = body["current"], let units = body["current_units"] else {
            throw ToolError(message: "The weather service sent a reply this app could not read.")
        }
        var result: [String: JSONValue] = [
            "source": "Open-Meteo",
            "latitude": body["latitude"] ?? .null,
            "longitude": body["longitude"] ?? .null,
            "time_zone": body["timezone"] ?? .null,
            "observed_at": current["time"] ?? .null,
            "current": .object([
                "conditions": .string(conditions(code: current["weather_code"]?.numberValue)),
                "temperature": current["temperature_2m"] ?? .null,
                "feels_like": current["apparent_temperature"] ?? .null,
                "humidity_percent": current["relative_humidity_2m"] ?? .null,
                "cloud_cover_percent": current["cloud_cover"] ?? .null,
                "precipitation": current["precipitation"] ?? .null,
                "wind_speed": current["wind_speed_10m"] ?? .null,
                "wind_gusts": current["wind_gusts_10m"] ?? .null,
                "wind_direction": .string(compassPoint(degrees: current["wind_direction_10m"]?.numberValue)),
                "is_daytime": .bool(current["is_day"]?.numberValue == 1),
            ]),
            "units": .object([
                "temperature": units["temperature_2m"] ?? "°C",
                "wind_speed": units["wind_speed_10m"] ?? "km/h",
                "precipitation": units["precipitation"] ?? "mm",
            ]),
        ]
        if let place { result["place"] = .string(place) }
        if let daily = body["daily"], let days = daily["time"]?.arrayValue {
            func value(_ key: String, _ index: Int) -> JSONValue {
                let column = daily[key]?.arrayValue ?? []
                return column.indices.contains(index) ? column[index] : .null
            }
            result["daily"] = .array(days.indices.map { index in
                [
                    "date": days[index],
                    "conditions": .string(conditions(code: value("weather_code", index).numberValue)),
                    "high": value("temperature_2m_max", index),
                    "low": value("temperature_2m_min", index),
                    "precipitation_chance_percent": value("precipitation_probability_max", index),
                    "precipitation_total": value("precipitation_sum", index),
                    "sunrise": value("sunrise", index),
                    "sunset": value("sunset", index),
                ]
            })
        }
        return .object(result)
    }

    /// Looks a place name up with Open-Meteo's geocoder.
    private func geocode(_ place: String) async throws -> (coordinate: CLLocationCoordinate2D, name: String) {
        let body = try await json(makeGeocodingRequest(place), from: "The place lookup")
        guard let found = body["results"]?.arrayValue?.first,
              let latitude = found["latitude"]?.numberValue, let longitude = found["longitude"]?.numberValue else {
            throw ToolError(message: "No place called \"\(place)\" was found. Try the name of a town or city, with its country.")
        }
        let name = [found["name"]?.stringValue, found["admin1"]?.stringValue, found["country"]?.stringValue]
            .compactMap { $0 }
            .reduce(into: [String]()) { names, name in if !names.contains(name) { names.append(name) } }
            .joined(separator: ", ")
        return (CLLocationCoordinate2D(latitude: latitude, longitude: longitude), name)
    }

    func makeGeocodingRequest(_ place: String) -> URLRequest {
        var components = URLComponents(url: Self.geocodingEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "name", value: place),
            URLQueryItem(name: "count", value: "1"),
            URLQueryItem(name: "language", value: locale.language.languageCode?.identifier ?? "en"),
            URLQueryItem(name: "format", value: "json"),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        return request
    }

    /// WMO weather interpretation codes, as Open-Meteo documents them.
    static func conditions(code: Double?) -> String {
        switch code.map(Int.init) {
        case 0: "Clear sky"
        case 1: "Mainly clear"
        case 2: "Partly cloudy"
        case 3: "Overcast"
        case 45: "Fog"
        case 48: "Freezing fog"
        case 51: "Light drizzle"
        case 53: "Drizzle"
        case 55: "Heavy drizzle"
        case 56, 57: "Freezing drizzle"
        case 61: "Light rain"
        case 63: "Rain"
        case 65: "Heavy rain"
        case 66, 67: "Freezing rain"
        case 71: "Light snow"
        case 73: "Snow"
        case 75: "Heavy snow"
        case 77: "Snow grains"
        case 80: "Light showers"
        case 81: "Showers"
        case 82: "Heavy showers"
        case 85: "Light snow showers"
        case 86: "Heavy snow showers"
        case 95: "Thunderstorm"
        case 96, 99: "Thunderstorm with hail"
        case .some(let other): "Unknown conditions (code \(other))"
        case nil: "Unknown conditions"
        }
    }

    static func compassPoint(degrees: Double?) -> String {
        guard let degrees else { return "unknown" }
        let points = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        return points[Int((degrees / 45).rounded()) % points.count]
    }

    // MARK: - News

    private func news(_ arguments: JSONValue) async throws -> JSONValue {
        let topic = arguments["topic"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var count = Self.defaultHeadlines
        if let wanted = arguments["count"]?.numberValue {
            guard let whole = Int(exactly: wanted), Self.headlineRange.contains(whole) else {
                throw ToolError(message: "`count` must be a whole number from \(Self.headlineRange.lowerBound) to \(Self.headlineRange.upperBound).")
            }
            count = whole
        }
        let (data, response) = try await fetch(makeNewsRequest(topic: topic), from: "The news service")
        guard response.statusCode == 200 else {
            throw ToolError(message: "The news service answered with HTTP \(response.statusCode), so there is no news to report.")
        }
        let items = NewsFeed.items(in: data)
        guard !items.isEmpty else {
            throw ToolError(message: topic.isEmpty
                ? "The news service sent no headlines this app could read."
                : "No recent stories about \"\(topic)\" were found.")
        }
        let now = now()
        return [
            "source": "Google News",
            "topic": topic.isEmpty ? "top stories" : .string(topic),
            "fetched_at": .string(Self.iso8601(now, in: timeZone)),
            "headlines": .array(items.prefix(count).map { item in
                var headline: [String: JSONValue] = ["title": .string(item.title)]
                if let publisher = item.publisher { headline["publisher"] = .string(publisher) }
                if let published = item.published {
                    headline["published"] = .string(Self.iso8601(published, in: timeZone))
                    headline["minutes_ago"] = .number(max(0, (now.timeIntervalSince(published) / 60).rounded()))
                }
                return .object(headline)
            }),
        ]
    }

    func makeNewsRequest(topic: String) -> URLRequest {
        let language = locale.language.languageCode?.identifier ?? "en"
        let region = locale.region?.identifier ?? "US"
        let endpoint = topic.isEmpty ? Self.newsEndpoint : Self.newsEndpoint.appending(path: "search")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = []
        if !topic.isEmpty { components.queryItems?.append(URLQueryItem(name: "q", value: topic)) }
        components.queryItems? += [
            URLQueryItem(name: "hl", value: "\(language)-\(region)"),
            URLQueryItem(name: "gl", value: region),
            URLQueryItem(name: "ceid", value: "\(region):\(language)"),
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 20
        return request
    }

    // MARK: - Fetching

    private func fetch(_ request: URLRequest, from service: String) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await LLMTransport.send(request, via: transport, retryDelays: retryDelays)
        } catch {
            throw ToolError(message: "\(service) could not be reached: \(error.localizedDescription)")
        }
    }

    /// A JSON reply, or a `ToolError` quoting the service's own reason for refusing.
    private func json(_ request: URLRequest, from service: String) async throws -> JSONValue {
        let (data, response) = try await fetch(request, from: service)
        let body = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard response.statusCode == 200 else {
            let reason = body?["reason"]?.stringValue ?? body?["error"]?.stringValue ?? "HTTP \(response.statusCode)"
            throw ToolError(message: "\(service) reported an error: \(reason)")
        }
        guard let body else { throw ToolError(message: "\(service) sent a reply this app could not read.") }
        return body
    }
}
