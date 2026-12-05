import ImageIO
import MapKit
import SwiftUI

private struct ElevationProfile: Sendable {
    let heights: [Double]
    let ascent: Int
    let minimum: Int
    let maximum: Int

    init(heights: [Double]) {
        // Smooth short terrain spikes before estimating accumulated ascent.
        let smoothed = heights.indices.map { index in
            guard index > 0, index < heights.count - 1 else { return heights[index] }
            return (heights[index - 1] + 2 * heights[index] + heights[index + 1]) / 4
        }
        self.heights = smoothed
        ascent = Int(zip(smoothed, smoothed.dropFirst()).reduce(0.0) { $0 + max(0, $1.1 - $1.0) }.rounded())
        minimum = Int(floor((smoothed.min() ?? 0) / 10)) * 10
        maximum = max(minimum + 10, Int(ceil((smoothed.max() ?? 0) / 10)) * 10)
    }
}

private actor TerrainTiles {
    static let shared = TerrainTiles()

    private static let zoom = 12
    private static let tileSize = 256
    private static let tileCount = 1 << zoom
    private let decoded = NSCache<NSString, NSData>()
    private let session: URLSession

    private struct Tile: Hashable, Sendable {
        let x: Int
        let y: Int

        var path: String { "\(TerrainTiles.zoom)/\(x)/\(y).png" }
    }

    private struct Pixel {
        let tile: Tile
        let offset: Int

        init(at point: MKMapPoint) {
            let world = MKMapRect.world.size.width
            let pixels = TerrainTiles.tileCount * TerrainTiles.tileSize
            let wrappedX = (point.x.truncatingRemainder(dividingBy: world) + world)
                .truncatingRemainder(dividingBy: world)
            let x = min(pixels - 1, Int(wrappedX / world * Double(pixels)))
            let y = Int(min(Double(pixels - 1), max(0, point.y / world * Double(pixels))))
            tile = Tile(x: x / TerrainTiles.tileSize, y: y / TerrainTiles.tileSize)
            offset = 4 * ((y % TerrainTiles.tileSize) * TerrainTiles.tileSize + x % TerrainTiles.tileSize)
        }
    }

    private enum Failure: Error {
        case emptyRoute, invalidTile
    }

    private init() {
        decoded.totalCostLimit = 8 * 1024 * 1024
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 32 * 1024 * 1024,
                                          diskPath: "BikeNavTerrain")
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        session = URLSession(configuration: configuration)
    }

    func profile(for points: [MKMapPoint]) async throws -> ElevationProfile {
        let samples = Self.sample(points)
        guard samples.count > 1 else { throw Failure.emptyRoute }

        let pixels = samples.map(Pixel.init(at:))
        let addresses = Array(Set(pixels.map(\.tile)))
        var dataByTile: [Tile: Data] = [:]
        // Keep download concurrency bounded for routes spanning many tiles.
        for batchStart in stride(from: 0, to: addresses.count, by: 4) {
            let batch = addresses[batchStart..<min(batchStart + 4, addresses.count)]
            try await withThrowingTaskGroup(of: (Tile, Data).self) { group in
                for address in batch {
                    group.addTask { (address, try await self.tile(at: address)) }
                }
                for try await (tile, data) in group {
                    dataByTile[tile] = data
                }
            }
        }
        try Task.checkCancellation()
        let heights = try pixels.map { pixel in
            guard let bytes = dataByTile[pixel.tile] else { throw Failure.invalidTile }
            let offset = pixel.offset
            // Mapzen Terrarium encoding stores metres in the three colour channels.
            return Double(bytes[offset]) * 256 + Double(bytes[offset + 1])
                + Double(bytes[offset + 2]) / 256 - 32768
        }
        return ElevationProfile(heights: heights)
    }

    private func tile(at address: Tile) async throws -> Data {
        try Task.checkCancellation()
        let key = address.path as NSString
        if let cached = decoded.object(forKey: key) { return cached as Data }

        let url = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(address.path)")!
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == Self.tileSize, image.height == Self.tileSize else { throw Failure.invalidTile }

        let colourSpace = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpaceCreateDeviceRGB()
        let stride = Self.tileSize * 4
        var pixels = Data(count: stride * Self.tileSize)
        let success = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: Self.tileSize, height: Self.tileSize,
                                          bitsPerComponent: 8, bytesPerRow: stride,
                                          space: colourSpace,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                                              | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.tileSize, height: Self.tileSize))
            return true
        }
        guard success else { throw Failure.invalidTile }
        decoded.setObject(pixels as NSData, forKey: key, cost: pixels.count)
        return pixels
    }

    private static func sample(_ points: [MKMapPoint]) -> [MKMapPoint] {
        let world = MKMapRect.world.size.width
        var segments: [(start: MKMapPoint, dx: Double, dy: Double, length: Double)] = []
        var distance = 0.0
        for (start, end) in zip(points, points.dropFirst()) {
            var dx = end.x - start.x
            if abs(dx) > world / 2 { dx += dx > 0 ? -world : world }
            let dy = end.y - start.y
            let latitude = (start.coordinate.latitude + end.coordinate.latitude) / 2
            let length = hypot(dx, dy) * MKMetersPerMapPointAtLatitude(latitude)
            guard length.isFinite, length > 0 else { continue }
            segments.append((start, dx, dy, length))
            distance += length
        }
        guard !segments.isEmpty, distance.isFinite else { return [] }

        let intervals = Int(min(160, max(1, ceil(distance / 50))))
        var index = 0
        var segmentStart = 0.0
        return (0...intervals).map { sample in
            let target = distance * Double(sample) / Double(intervals)
            while index < segments.count - 1 && target > segmentStart + segments[index].length {
                segmentStart += segments[index].length
                index += 1
            }
            let segment = segments[index]
            let fraction = min(1, max(0, (target - segmentStart) / segment.length))
            return MKMapPoint(x: segment.start.x + segment.dx * fraction,
                              y: segment.start.y + segment.dy * fraction)
        }
    }
}

struct RouteTerrain {
    let ascent: Int
    let steepest: Double?
}

struct RouteElevationView: View {
    let polyline: MKPolyline
    let routeDistance: Double
    @State private var profile: ElevationProfile?
    @State private var unavailable = false

    static func terrain(for route: BikeRoute) async throws -> RouteTerrain {
        let profile = try await profile(for: route.polyline)
        return terrain(profile, distance: route.distance)
    }

    private static func terrain(_ profile: ElevationProfile, distance routeDistance: Double) -> RouteTerrain {
        let spacing = routeDistance / Double(max(1, profile.heights.count - 1))
        let span = Int(ceil(100 / max(1, spacing)))
        let distance = Double(span) * spacing
        let steepest: Double?
        // Use at least 100 m to avoid exaggerating single noisy terrain samples.
        if span < profile.heights.count, distance >= 100, spacing <= 125 {
            let heights = profile.heights
            steepest = zip(heights, heights.dropFirst(span))
                .map { max(0, ($1 - $0) / distance * 100) }.max()
        } else {
            steepest = nil
        }
        return RouteTerrain(ascent: profile.ascent, steepest: steepest)
    }

    private static func profile(for polyline: MKPolyline) async throws -> ElevationProfile {
        let points = Array(UnsafeBufferPointer(start: polyline.points(), count: polyline.pointCount))
        return try await TerrainTiles.shared.profile(for: points)
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Elevation")
                    .font(.caption.weight(.semibold))
                if let profile {
                    Text("+\(profile.ascent) m ascent")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let grade = Self.terrain(profile, distance: routeDistance).steepest {
                        Text("\(grade.formatted(.number.precision(.fractionLength(1))))% max climb")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Link("Terrain credits",
                         destination: URL(string: "https://github.com/tilezen/joerd/blob/master/docs/attribution.md")!)
                        .font(.caption2)
                }
            }

            if let profile {
                chart(profile)
            } else if unavailable {
                Text("Elevation unavailable")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Loading elevation")
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 4)
        .frame(minHeight: 56)
        .background(.regularMaterial)
        .task {
            guard profile == nil else { return }
            unavailable = false
            do {
                let result = try await Self.profile(for: polyline)
                try Task.checkCancellation()
                profile = result
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }

    private func chart(_ profile: ElevationProfile) -> some View {
        HStack(spacing: 6) {
            Canvas { context, size in
                let inset: CGFloat = 3
                let span = Double(profile.maximum - profile.minimum)
                let points = profile.heights.enumerated().map { index, height in
                    let distanceFraction = Double(index) / Double(profile.heights.count - 1)
                    let heightFraction = (height - Double(profile.minimum)) / span
                    return CGPoint(x: inset + (size.width - 2 * inset) * distanceFraction,
                                   y: size.height - inset - (size.height - 2 * inset) * heightFraction)
                }
                guard let first = points.first, let last = points.last else { return }
                var line = Path()
                line.move(to: first)
                line.addLines(Array(points.dropFirst()))
                var fill = line
                fill.addLine(to: CGPoint(x: last.x, y: size.height))
                fill.addLine(to: CGPoint(x: first.x, y: size.height))
                fill.closeSubpath()
                context.fill(fill, with: .color(.blue.opacity(0.15)))
                context.stroke(line, with: .color(.blue), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))

            }

            VStack(alignment: .trailing, spacing: 0) {
                Text("\(profile.maximum) m")
                Spacer(minLength: 0)
                Text("\(profile.minimum) m")
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .frame(height: 48)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Route elevation chart")
        .accessibilityValue("Scale from \(profile.minimum) to \(profile.maximum) metres")
    }
}
