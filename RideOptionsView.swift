import SwiftUI

struct RideOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var prefersOSM: Bool
    @Binding var avoidHighways: Bool
    @Binding var profile: OSMRouteProfile
    @Binding var preferGentlerClimbs: Bool
    @Binding var learnMyRoutes: Bool
    @Binding var eBike: Bool
    @Binding var cruisingSpeed: Int
    @Binding var bicycleType: ValhallaBicycleType
    @Binding var routeStyle: ValhallaRouteStyle
    @Binding var avoidBadSurfaces: Bool
    @Binding var useTracks: Bool
    @Binding var useLivingStreets: Bool
    @Binding var avoidFerries: Bool
    @Binding var preferBikeInfrastructure: Bool
    let osmReady: Bool

    private var useOSM: Bool { prefersOSM && osmReady }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("OSM routing", isOn: Binding(get: { useOSM }, set: { prefersOSM = $0 }))
                        .disabled(!osmReady)
                    if !useOSM {
                        Toggle("Avoid highways", isOn: $avoidHighways)
                    }
                } footer: {
                    if !osmReady {
                        Text("OSM routing is available after the regional download. Allow location access or choose a starting point to begin.")
                    }
                }
                if useOSM {
                    Section {

                        Picker("Bike type", selection: $bicycleType) {
                            ForEach(ValhallaBicycleType.allCases) { value in Text(value.rawValue).tag(value) }
                        }
                        Picker("Route style", selection: $routeStyle) {
                            ForEach(ValhallaRouteStyle.allCases) { value in Text(value.rawValue).tag(value) }
                        }
                        Toggle("Avoid rough surfaces", isOn: $avoidBadSurfaces)
                        Toggle("Prefer cycleways and bike lanes", isOn: $preferBikeInfrastructure)
                        Toggle("Allow cycle tracks", isOn: $useTracks)
                        Toggle("Use living streets", isOn: $useLivingStreets)
                        Toggle("Avoid ferries", isOn: $avoidFerries)
                    } header: {
                        Text("Valhalla bicycle preferences")
                    } footer: {
                        Text("These preferences affect OSM routes. Valhalla uses weighted preferences, so a setting may be relaxed when no practical alternative exists.")
                    }
                    Section {
                        Picker("Preferred route", selection: $profile) {
                            ForEach(OSMRouteProfile.allCases) { value in
                                Text(value.rawValue).tag(value)
                            }
                        }
                    } footer: {
                        Text("BikeNav compares Direct, Balanced and Quieter. Profiles that find the same path share a row.")
                    }
                }
                Section {
                    Toggle("Prefer gentler climbs", isOn: $preferGentlerClimbs)
                } footer: {
                    Text("Ranks the available routes by estimated sustained gradient and total ascent.")
                }
                Section {
                    Toggle("Learn my routes", isOn: $learnMyRoutes)
                } footer: {
                    Text("After you take the same detour on four rides, BikeNav tries it in future route previews. Your learning history is stored on this device.")
                }
                Section {
                    Toggle("E-bike", isOn: $eBike)
                    if eBike {
                        Stepper("Cruising speed: \(cruisingSpeed) km/h", value: $cruisingSpeed, in: 10...35)
                    }
                } footer: {
                    Text("Cruising speed is used for estimated ride time.")
                }
            }
            .navigationTitle("Ride preferences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
