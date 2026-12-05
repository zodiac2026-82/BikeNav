import Foundation
import MapKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let bikeNavGPX = UTType(importedAs: "com.topografix.gpx", conformingTo: .xml)
}

struct GPXRouteDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.bikeNavGPX, .xml] }
    let data: Data

    init(route: SavedRideRoute) {
        let name = route.name.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let points = route.points.map { "<trkpt lat=\"\($0.lat)\" lon=\"\($0.lon)\"/>" }.joined(separator: "\n")
        data = Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="BikeNav" xmlns="http://www.topografix.com/GPX/1/1">
        <trk><name>\(name)</name><trkseg>
        \(points)
        </trkseg></trk>
        </gpx>
        """.utf8)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

final class GPXRouteReader: NSObject, XMLParserDelegate {
    enum ImportError: LocalizedError {
        case invalid, multiple

        var errorDescription: String? {
            switch self {
            case .invalid: "The GPX file needs a valid track or route with at least two points."
            case .multiple: "This GPX file contains multiple routes or disconnected tracks. Import one continuous route at a time."
            }
        }
    }

    private var segments: [[RoutePoint]] = []
    private var currentPoints: [RoutePoint] = []
    private var name: String?
    private var readingName = false
    private var nameText = ""
    private var insideRoute = false
    private var isGPX = false

    static func importRoute(from url: URL) throws -> SavedRideRoute {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let parser = XMLParser(contentsOf: url) else { throw ImportError.invalid }
        let reader = GPXRouteReader()
        parser.delegate = reader
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), reader.isGPX else { throw ImportError.invalid }

        var points: [RoutePoint] = []
        for segment in reader.segments where !segment.isEmpty {
            if let previous = points.last {
                let gap = MKMapPoint(previous.coordinate).distance(to: MKMapPoint(segment[0].coordinate))
                guard gap <= 20 else { throw ImportError.multiple }
            }
            points.append(contentsOf: segment)
        }
        let distance = zip(points, points.dropFirst()).reduce(0.0) {
            $0 + MKMapPoint($1.0.coordinate).distance(to: MKMapPoint($1.1.coordinate))
        }
        guard let last = points.last, points.count >= 2, distance > 0 else { throw ImportError.invalid }
        let title = reader.name ?? url.deletingPathExtension().lastPathComponent
        return SavedRideRoute(name: title, points: points, distance: distance, expectedTime: distance / 5,
                              destination: RideWaypoint(name: title, point: last), fixedTrack: true)
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        switch name {
        case "gpx": isGPX = true
        case "trk", "rte": insideRoute = true
        case "name" where insideRoute && self.name == nil:
            readingName = true
            nameText = ""
        case "trkpt", "rtept":
            guard let lat = attributes["lat"].flatMap(Double.init),
                  let lon = attributes["lon"].flatMap(Double.init),
                  CLLocationCoordinate2DIsValid(.init(latitude: lat, longitude: lon)) else {
                parser.abortParsing()
                return
            }
            currentPoints.append(RoutePoint(lat: lat, lon: lon))
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if readingName { nameText += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if name == "name", readingName {
            let trimmed = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { self.name = trimmed }
            readingName = false
        }
        if name == "trkseg" || name == "rte" {
            if !currentPoints.isEmpty { segments.append(currentPoints) }
            currentPoints.removeAll()
        }
        if name == "rte" || name == "trk" { insideRoute = false }
    }
}
