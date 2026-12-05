import SwiftUI

struct RideOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var profile: OSMRouteProfile
    @Binding var preferGentlerClimbs: Bool
    @Binding var eBike: Bool
    @Binding var cruisingSpeed: Int
    let useOSM: Bool

    var body: some View {
        NavigationStack {
            Form {
                if useOSM {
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
