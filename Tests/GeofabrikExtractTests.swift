import Foundation

@main
struct GeofabrikExtractTests {
    static func main() async throws {
        let windows: [GeofabrikExtracts.Window] = [
            .init(south: -35.02, west: 138.51, north: -34.88, east: 138.67),
            .init(south: 48.80, west: 2.22, north: 48.92, east: 2.44),
            .init(south: 49.21, west: -123.23, north: 49.33, east: -123.02),
            .init(south: 35.58, west: 139.62, north: 35.78, east: 139.85),
            .init(south: 47.12, west: 9.52, north: 47.15, east: 9.55)
        ]
        let source = GeofabrikExtracts()
        let extracts = try await source.extracts(covering: windows)
        let ids = extracts.compactMap { $0?.id }
        print(ids)
        precondition(ids == ["south-australia", "ile-de-france", "southcoast-admreg", "kanto", "liechtenstein"])
        guard let sample = extracts.last ?? nil else { fatalError("Missing extract") }
        let cache = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let first = try await source.download(sample, to: cache)
        let again = try await source.download(sample, to: cache)
        precondition(first == again)
        print("Downloaded and reused \(again.lastPathComponent)")
    }
}
