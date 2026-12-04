import Foundation

// freedesk-weather: reads the current weather and an hourly forecast from
// Open-Meteo (no key needed) and writes FreeDesk's weather widget file
// (`forecast` panel, docs/widgets.md).
//
//   freedesk-weather [--config <file>] [--out <file>]
//
// The location comes from a local config file, never from the repository:
//   { "latitude": 52.52, "longitude": 13.41, "place": "Berlin" }
// Defaults: config ~/Library/Application Support/FreeDesk/weather-config.json,
// output ~/Library/Application Support/FreeDesk/widgets/weather.widget.json.
// Exit status 0 when the file was written, 1 otherwise.

struct Location: Decodable {
    let latitude: Double
    let longitude: Double
    let place: String?
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("freedesk-weather: \(message)\n".utf8))
    exit(1)
}

let support = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/FreeDesk", isDirectory: true)
var configURL = support.appendingPathComponent("weather-config.json")
var outURL = support.appendingPathComponent("widgets/weather.widget.json")

var args = CommandLine.arguments.dropFirst()
while let a = args.popFirst() {
    switch a {
    case "--config": guard let v = args.popFirst() else { fail("--config needs a file") }; configURL = URL(fileURLWithPath: v)
    case "--out": guard let v = args.popFirst() else { fail("--out needs a file") }; outURL = URL(fileURLWithPath: v)
    case "-h", "--help":
        print("usage: freedesk-weather [--config <file>] [--out <file>]")
        exit(0)
    default: fail("unknown argument \(a)")
    }
}

guard let configData = FileManager.default.contents(atPath: configURL.path) else {
    fail("no config at \(configURL.path); write {\"latitude\": …, \"longitude\": …, \"place\": \"…\"}")
}
let location: Location
do { location = try JSONDecoder().decode(Location.self, from: configData) } catch { fail("config: \(error)") }

// MARK: Open-Meteo

struct Forecast: Decodable {
    struct Current: Decodable {
        let time: String
        let temperature_2m: Double
        let apparent_temperature: Double
        let weather_code: Int
    }
    struct Hourly: Decodable {
        let time: [String]
        let temperature_2m: [Double]
        let weather_code: [Int]
    }
    struct Daily: Decodable {
        let temperature_2m_max: [Double]
        let temperature_2m_min: [Double]
    }
    let current: Current
    let hourly: Hourly
    let daily: Daily
}

var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
comps.queryItems = [
    .init(name: "latitude", value: String(location.latitude)),
    .init(name: "longitude", value: String(location.longitude)),
    .init(name: "current", value: "temperature_2m,apparent_temperature,weather_code"),
    .init(name: "hourly", value: "temperature_2m,weather_code"),
    .init(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
    .init(name: "timezone", value: "auto"),
    .init(name: "forecast_days", value: "2"),
]

let semaphore = DispatchSemaphore(value: 0)
nonisolated(unsafe) var fetched: Result<Data, Error> = .failure(URLError(.unknown))
var request = URLRequest(url: comps.url!)
request.timeoutInterval = 30
URLSession.shared.dataTask(with: request) { data, response, error in
    if let error { fetched = .failure(error) }
    else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
        fetched = .failure(URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]))
    } else { fetched = .success(data ?? Data()) }
    semaphore.signal()
}.resume()
semaphore.wait()

let forecast: Forecast
do { forecast = try JSONDecoder().decode(Forecast.self, from: try fetched.get()) } catch { fail("Open-Meteo: \(error.localizedDescription)") }

/// WMO weather code → the widget format's condition and a label.
func condition(_ code: Int) -> (String, String) {
    switch code {
    case 0: return ("clear", "Clear")
    case 1: return ("mostly-clear", "Mainly clear")
    case 2: return ("partly-cloudy", "Partly cloudy")
    case 3: return ("cloudy", "Overcast")
    case 45, 48: return ("fog", "Fog")
    case 51: return ("drizzle", "Light drizzle")
    case 53: return ("drizzle", "Drizzle")
    case 55: return ("drizzle", "Heavy drizzle")
    case 56, 57: return ("drizzle", "Freezing drizzle")
    case 61: return ("rain", "Light rain")
    case 63: return ("rain", "Rain")
    case 65: return ("rain", "Heavy rain")
    case 66, 67: return ("rain", "Freezing rain")
    case 71: return ("snow", "Light snow")
    case 73: return ("snow", "Snow")
    case 75: return ("snow", "Heavy snow")
    case 77: return ("snow", "Snow grains")
    case 80, 81: return ("showers", "Showers")
    case 82: return ("showers", "Heavy showers")
    case 85, 86: return ("snow", "Snow showers")
    case 95, 96, 99: return ("thunderstorm", "Thunderstorm")
    default: return ("cloudy", "—")
    }
}

// The next five hours: the first hourly time after the current time (at
// 08:15 the strip starts at 09h). The three hourly arrays must be read
// together; a shorter array limits all three.
let h = forecast.hourly
let count = min(h.time.count, h.temperature_2m.count, h.weather_code.count)
if Set([h.time.count, h.temperature_2m.count, h.weather_code.count]).count > 1 {
    FileHandle.standardError.write(Data("freedesk-weather: the hourly arrays have different lengths; using the first \(count)\n".utf8))
}
var hours: [[String: Any]] = []
if let start = h.time.prefix(count).firstIndex(where: { $0 > forecast.current.time }) {
    for i in start..<min(start + 5, count) {
        let hh = String(h.time[i].suffix(5).prefix(2))   // "HH" from "…THH:MM"
        hours.append(["label": "\(hh)h", "temperature": h.temperature_2m[i], "condition": condition(h.weather_code[i]).0])
    }
}

let (cond, label) = condition(forecast.current.weather_code)
let place = location.place ?? "Weather"
let temp = Int(forecast.current.temperature_2m.rounded())
let iso = ISO8601DateFormatter()
iso.formatOptions = [.withInternetDateTime]
iso.timeZone = .current

var panel: [String: Any] = [
    "kind": "forecast",
    "header": place,
    "unit": "C",
    "current": ["temperature": forecast.current.temperature_2m, "feelsLike": forecast.current.apparent_temperature,
                "condition": cond, "label": label],
    "hourly": hours,
]
if let mx = forecast.daily.temperature_2m_max.first { panel["high"] = mx }
if let mn = forecast.daily.temperature_2m_min.first { panel["low"] = mn }

let document: [String: Any] = [
    "format": "freedesk.widget/1",
    "id": "weather",
    "title": "Weather",
    "asOf": iso.string(from: Date()),
    // The job runs every 20 minutes; an hour without a new file means it stopped.
    "staleAfter": 3600,
    "tile": ["kind": "text", "label": place, "value": "\(temp)° \(label)"],
    "panel": panel,
]

// Write a temporary file in the same folder and rename it over the widget
// file, so FreeDesk never reads half a file.
do {
    let data = try JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    let dir = outURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let temp = dir.appendingPathComponent(".\(outURL.lastPathComponent).\(UUID().uuidString).tmp")
    try data.write(to: temp)
    if rename(temp.path, outURL.path) != 0 {
        try? FileManager.default.removeItem(at: temp)
        fail("cannot replace \(outURL.path): \(String(cString: strerror(errno)))")
    }
} catch {
    fail("cannot write \(outURL.path): \(error)")
}
print("freedesk-weather: wrote \(outURL.path) (\(temp)° \(label), \(place))")
