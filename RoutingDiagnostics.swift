import Foundation
import SwiftUI
import UIKit

final class RoutingTrace: @unchecked Sendable {
    private let start = ProcessInfo.processInfo.systemUptime
    private let lock = NSLock()
    private let file: URL?

    static var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("RoutingDiagnostics", isDirectory: true)
    }

    init(preview: Bool) {
        let files = FileManager.default
        var folder = Self.directory
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            var properties = URLResourceValues()
            properties.isExcludedFromBackup = true
            try? folder.setResourceValues(properties)
            let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
            let url = folder.appendingPathComponent("OSM-\(stamp)-\(UUID().uuidString.prefix(4)).txt")
            try Data().write(to: url)
            file = url
        } catch {
            file = nil
        }
        for old in Self.logs().dropFirst(12) { try? files.removeItem(at: old) }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        mark("start \(preview ? "preview" : "reroute") ios=\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)")
    }

    static func logs() -> [URL] {
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return (files ?? []).filter { $0.pathExtension == "txt" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func mark(_ message: String) {
        guard let file else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let line = String(format: "%8.2fs  %@\n", elapsed, message)
        lock.lock()
        defer { lock.unlock() }
        guard let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    func finish(_ error: Error) {
        // Error strings from the router may include coordinates or local paths.
        let failure = error as NSError
        mark(Task.isCancelled ? "cancelled" : "failed domain=\(failure.domain) code=\(failure.code)")
    }
}

struct RoutingDiagnosticsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var files = RoutingTrace.logs()
    @State private var selected: URL?
    @State private var copied = false
    @State private var contents = ""

    var body: some View {
        NavigationStack {
            Group {
                if files.isEmpty {
                    ContentUnavailableView("No routing logs", systemImage: "doc.text",
                                           description: Text("Turn on OSM routing and preview a route to record timings."))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            Picker("Routing log", selection: $selected) {
                                ForEach(files, id: \.self) { file in
                                    let date = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate
                                    Text(date?.formatted(date: .abbreviated, time: .standard) ?? file.lastPathComponent)
                                        .tag(Optional(file))
                                }
                            }
                            .pickerStyle(.menu)

                            HStack {
                                Button(copied ? "Copied" : "Copy log", systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = contents
                                    copied = true
                                }
                                .disabled(contents.isEmpty)
                                if let selected {
                                    ShareLink(item: selected) {
                                        Label("Share file", systemImage: "square.and.arrow.up")
                                    }
                                }
                            }
                            .buttonStyle(.bordered)

                            Text(contents)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("OSM diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { selected = files.first }
            .onChange(of: selected, initial: true) {
                contents = selected.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                copied = false
            }
        }
    }
}
