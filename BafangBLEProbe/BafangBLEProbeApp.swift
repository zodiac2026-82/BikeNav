import SwiftUI
import UIKit

@main
struct BafangBLEProbeApp: App {
    var body: some Scene {
        WindowGroup { ProbeView() }
    }
}

@MainActor
private struct ProbeView: View {
    @StateObject private var probe = BluetoothProbe()
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(probe.status).foregroundStyle(.secondary)
                    if probe.selected == nil {
                        if probe.scanning {
                            Button("Stop scan", systemImage: "stop.circle", action: probe.stopScan)
                        } else {
                            Button("Scan for devices", systemImage: "antenna.radiowaves.left.and.right", action: probe.scan)
                        }
                    }
                }

                if probe.selected == nil && !probe.devices.isEmpty {
                    Section("Nearby devices") {
                        ForEach(probe.devices) { device in
                            Button {
                                probe.connect(device)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(device.name)
                                    Text(deviceSubtitle(device))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .disabled(!device.connectable)
                        }
                    }
                }

                if let device = probe.selected {
                    Section {
                        Text(device.name)
                        if probe.connected {
                            Button(probe.reading ? "Reading values…" : "Read values", systemImage: "text.magnifyingglass", action: probe.readValues)
                                .disabled(!probe.canRead)
                            if probe.listening {
                                Button("Stop listening", systemImage: "stop.circle", action: probe.stopListening)
                            } else {
                                Button("Listen for updates", systemImage: "waveform", action: probe.listen)
                                    .disabled(!probe.canListen)
                            }
                        }
                        Button(probe.connected ? "Disconnect" : "Cancel connection", role: .destructive, action: probe.disconnect)
                            .disabled(probe.disconnecting)
                    } header: {
                        Text("Display")
                    } footer: {
                        Text("Listening captures up to 30 seconds of Bluetooth updates.")
                    }
                }

                Section {
                    if probe.lines.isEmpty {
                        Text("Scan and connect to start a log.").foregroundStyle(.secondary)
                    } else {
                        Text(probe.lines.suffix(18).joined(separator: "\n"))
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                        Button("Clear log", role: .destructive, action: probe.clearLog)
                    }
                } header: {
                    Text("Recent log")
                } footer: {
                    Text("Copy log includes earlier entries. Review raw Bluetooth values before sharing.")
                }
            }
            .navigationTitle("Bafang BLE Probe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Copy log", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = probe.exportLog()
                    copied = true
                }
                .disabled(probe.lines.isEmpty)
            }
            .alert("Log copied", isPresented: $copied) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func deviceSubtitle(_ device: BluetoothProbe.Device) -> String {
        var parts: [String] = []
        if device.matchesDisplay { parts.append("Possible Bafang display") }
        if device.signal != 127 { parts.append("\(device.signal) dBm") }
        if !device.connectable { parts.append("Broadcast only") }
        return parts.isEmpty ? "Bluetooth LE" : parts.joined(separator: " · ")
    }
}
