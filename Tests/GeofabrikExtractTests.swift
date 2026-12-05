import Foundation

@main
struct GeofabrikExtractTests {
    static func main() throws {
        let windows: [GeofabrikExtracts.Window] = [
            .init(south: -35.02, west: 138.51, north: -34.88, east: 138.67),
            .init(south: 48.80, west: 2.22, north: 48.92, east: 2.44),
            .init(south: 49.21, west: -123.23, north: 49.33, east: -123.02),
            .init(south: 35.58, west: 139.62, north: 35.78, east: 139.85),
            .init(south: 47.12, west: 9.52, north: 47.15, east: 9.55)
        ]
        let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
        let extracts = try GeofabrikExtracts.extracts(covering: windows, in: Data(contentsOf: fixture))
        let ids = extracts.compactMap { $0?.id }
        precondition(ids == ["south-australia", "ile-de-france", "southcoast-admreg", "kanto", "liechtenstein"])
        precondition(extracts.allSatisfy { $0?.url.host == "download.geofabrik.de" })
        let insecure = URL(string: "http://download.geofabrik.de/australia-oceania/australia/south-australia/south-australia-261204.osm.pbf")!
        precondition(GeofabrikExtracts.secureRedirect(insecure)?.scheme == "https")
        precondition(GeofabrikExtracts.secureRedirect(URL(string: "https://example.org/data.osm.pbf")!) == nil)
        precondition(GeofabrikExtracts.secureRedirect(URL(string: "https://download.geofabrik.de/index-v1.json")!) == nil)
        print(ids)
    }
}
