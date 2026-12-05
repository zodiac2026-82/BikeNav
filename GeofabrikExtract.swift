import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GeofabrikExtracts {
    struct Window: Codable, Sendable {
        let south, west, north, east: Double
        fileprivate var corners: [[Double]] {
            [[west, south], [east, south], [east, north], [west, north]]
        }
    }

    struct Extract: Sendable {
        let id: String
        let url: URL
    }

    private struct Index: Decodable {
        struct Feature: Decodable {
            struct Properties: Decodable {
                let id: String
                let urls: [String: URL]
            }
            let properties: Properties
            let geometry: Geometry?
        }
        let features: [Feature]
    }

    private struct Geometry: Decodable {
        let polygons: [[[[Double]]]]
        private enum Key: String, CodingKey { case type, coordinates }
        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: Key.self)
            switch try data.decode(String.self, forKey: .type) {
            case "Polygon": polygons = [try data.decode([[[Double]]].self, forKey: .coordinates)]
            case "MultiPolygon": polygons = try data.decode([[[[Double]]]].self, forKey: .coordinates)
            default: polygons = []
            }
        }
    }

    func extracts(covering windows: [Window], indexDirectory: URL, record: (String) -> Void) async throws -> [Extract?] {
        let cached = indexDirectory.appendingPathComponent("geofabrik-index.json")
        if let modified = try? cached.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
           Date().timeIntervalSince(modified) < 24 * 60 * 60,
           let data = try? Data(contentsOf: cached),
           let selections = try? Self.extracts(covering: windows, in: data) {
            record("index.cache.hit")
            return selections
        }
        let url = URL(string: "https://download.geofabrik.de/index-v1.json")!
        record("index.download.start")
        let (data, response) = try await URLSession.shared.data(from: url)
        record("index.download.end bytes=\(data.count)")
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let selections = try Self.extracts(covering: windows, in: data)
        try data.write(to: cached, options: .atomic)
        record("index.selection.end")
        return selections
    }

    static func extracts(covering windows: [Window], in data: Data) throws -> [Extract?] {
        let features = try JSONDecoder().decode(Index.self, from: data).features
        return windows.map { window in
            features.compactMap { feature -> (Extract, Double)? in
                guard let url = feature.properties.urls["pbf"], Self.isSource(url),
                      let polygons = feature.geometry?.polygons,
                      polygons.contains(where: { Self.covers(window, polygon: $0) })
                else { return nil }
                let area = polygons.reduce(0) { total, polygon in
                    total + (polygon.first.map(Self.area) ?? 0)
                }
                return (Extract(id: feature.properties.id, url: url), area)
            }.min { $0.1 < $1.1 }?.0
        }
    }

    static func extractFile(_ id: String, in directory: URL) throws -> URL {
        guard id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw URLError(.badURL)
        }
        return directory.appendingPathComponent(id + ".osm.pbf")
    }

    static func freshExtract(_ url: URL) -> Bool {
        guard let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return false }
        return Date().timeIntervalSince(modified) < 30 * 24 * 60 * 60
    }

    // Background URLSession follows redirects itself. Resolve Geofabrik's dated
    // file over HTTPS before scheduling the background transfer.
    func backgroundURL(for extract: Extract) async throws -> URL {
        guard Self.isSource(extract.url) else { throw URLError(.badURL) }
        let session = URLSession(configuration: .ephemeral, delegate: SecureRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: extract.url)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let finalURL = response.url, Self.isSource(finalURL) else { throw URLError(.badServerResponse) }
        return finalURL
    }

    func download(_ extract: Extract, to directory: URL, record: (String) -> Void) async throws -> URL {
        guard Self.isSource(extract.url) else { throw URLError(.badURL) }
        let destination = try Self.extractFile(extract.id, in: directory)
        if Self.freshExtract(destination) {
            let bytes = (try? destination.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            record("extract.cache.hit bytes=\(bytes)")
            return destination
        }
        let session = URLSession(configuration: .default, delegate: SecureRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        record("extract.download.start")
        let (temporary, response) = try await session.download(from: extract.url)
        let bytes = (try? temporary.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        record("extract.download.end bytes=\(bytes) status=\((response as? HTTPURLResponse)?.statusCode ?? 0)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Self.saveDownload(temporary, response: response, to: destination)
        record("extract.save.end")
        return destination
    }

    static func saveDownload(_ temporary: URL, response: URLResponse?, to destination: URL) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let finalURL = response?.url, Self.isSource(finalURL) else { throw URLError(.badServerResponse) }

        let handle = try FileHandle(forReadingFrom: temporary)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 64),
              header.range(of: Data("OSMHeader".utf8)) != nil else { throw URLError(.cannotDecodeRawData) }

        let files = FileManager.default
        let directory = destination.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let staging = directory.appendingPathComponent(UUID().uuidString + ".pbf")
        defer { try? files.removeItem(at: staging) }
        try files.moveItem(at: temporary, to: staging)
        try files.setAttributes([.modificationDate: Date()], ofItemAtPath: staging.path)
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: staging)
        } else {
            try files.moveItem(at: staging, to: destination)
        }
    }

    // Geofabrik sometimes redirects a latest URL to a dated extract using HTTP.
    // Keep those downloads on HTTPS without relaxing iOS App Transport Security.
    static func secureRedirect(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "https" || parts.scheme == "http",
              parts.user == nil, parts.password == nil, parts.port == nil
        else { return nil }
        parts.scheme = "https"
        guard let secured = parts.url, isSource(secured) else { return nil }
        return secured
    }

    private final class SecureRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, let secured = GeofabrikExtracts.secureRedirect(url) else {
                completionHandler(nil)
                return
            }
            var request = request
            request.url = secured
            completionHandler(request)
        }
    }

    private static func isSource(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "download.geofabrik.de" && url.path.hasSuffix(".osm.pbf")
    }

    private static func covers(_ window: Window, polygon: [[[Double]]]) -> Bool {
        guard window.south < window.north, window.west < window.east,
              let exterior = polygon.first, exterior.count >= 4,
              polygon.allSatisfy({ $0.allSatisfy { $0.count >= 2 } }) else { return false }
        let corners = window.corners
        guard corners.allSatisfy({ point in
            inside(point, ring: exterior) && !polygon.dropFirst().contains { inside(point, ring: $0) }
        }) else { return false }
        let edges = Array(zip(corners, Array(corners.dropFirst()) + [corners[0]]))
        for ring in polygon {
            for (a, b) in zip(ring, ring.dropFirst()) {
                if (window.west...window.east).contains(a[0]) && (window.south...window.north).contains(a[1]) {
                    return false
                }
                if edges.contains(where: { intersects(a, b, $0.0, $0.1) }) { return false }
            }
        }
        return true
    }

    private static func inside(_ point: [Double], ring: [[Double]]) -> Bool {
        var inside = false
        for (a, b) in zip(ring, ring.dropFirst()) {
            if (a[1] > point[1]) != (b[1] > point[1]),
               point[0] < a[0] + (b[0] - a[0]) * (point[1] - a[1]) / (b[1] - a[1]) {
                inside.toggle()
            }
        }
        return inside
    }

    private static func intersects(_ a: [Double], _ b: [Double], _ c: [Double], _ d: [Double]) -> Bool {
        func side(_ a: [Double], _ b: [Double], _ p: [Double]) -> Double {
            (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])
        }
        return side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0
    }

    private static func area(_ ring: [[Double]]) -> Double {
        guard ring.allSatisfy({ $0.count >= 2 }) else { return 0 }
        let sum = zip(ring, ring.dropFirst()).reduce(0.0) { total, edge in
            let (a, b) = edge
            return total + a[0] * b[1] - b[0] * a[1]
        }
        return abs(sum) / 2
    }
}
