import CoreLocation
import SwiftUI
import UIKit

@MainActor
final class OSMPreparation: ObservableObject {
    enum Status {
        case waiting, finding, downloading(Int64, Int64), ready, failed

        var isReady: Bool {
            if case .ready = self { return true }
            return false
        }
    }

    static let shared = OSMPreparation()
    static let cacheRoot = URL.applicationSupportDirectory.appendingPathComponent("GeofabrikRouting-v1", isDirectory: true)
    nonisolated static let identifier = "com.zodiac202682.bikenav.osm-download"
    @Published private(set) var status: Status = .waiting
    private var driver: DownloadDriver?
    private var restoring = false
    private var restored = false
    private var candidate: CLLocationCoordinate2D?
    private var backgroundCompletion: (() -> Void)?

    var isReady: Bool { status.isReady }

    private init() {
        if Self.hasCachedExtract() { status = .ready }
    }

    private static func hasCachedExtract() -> Bool {
        let folder = cacheRoot.appendingPathComponent("extracts", isDirectory: true)
        let contents = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return contents?.contains { $0.lastPathComponent.hasSuffix(".osm.pbf") && GeofabrikExtracts.freshExtract($0) } ?? false
    }

    func restore() async {
        guard !restoring, !restored else { return }
        restoring = true
        let transfers = await downloadDriver().session.allTasks
        restoring = false
        restored = true
        if let active = transfers.first, case .waiting = status {
            status = .downloading(active.countOfBytesReceived, active.countOfBytesExpectedToReceive)
        } else if Self.hasCachedExtract() {
            status = .ready
        }
        await startIfNeeded()
    }

    func offer(_ coordinate: CLLocationCoordinate2D) async {
        candidate = coordinate
        if restored {
            await startIfNeeded()
        } else {
            await restore()
        }
    }

    func retry() async {
        status = .waiting
        await startIfNeeded()
    }

    func handleBackgroundEvents(completion: @escaping () -> Void) {
        backgroundCompletion = completion
        _ = downloadDriver().session
    }

    private func downloadDriver() -> DownloadDriver {
        if let driver { return driver }
        let folder = Self.cacheRoot.appendingPathComponent("extracts", isDirectory: true)
        let driver = DownloadDriver(directory: folder) { [weak self] event in
            DispatchQueue.main.async { [weak self] in
                self?.receive(event)
            }
        }
        self.driver = driver
        return driver
    }

    private func receive(_ event: DownloadDriver.Event) {
        switch event {
        case .progress(let received, let expected):
            if !isReady { status = .downloading(received, expected) }
        case .saved:
            status = .ready
        case .failed:
            if !isReady { status = .failed }
        case .backgroundEventsFinished:
            let completion = backgroundCompletion
            backgroundCompletion = nil
            completion?()
        }
    }

    private func startIfNeeded() async {
        guard case .waiting = status, let candidate else { return }
        if Self.hasCachedExtract() {
            status = .ready
            return
        }

        status = .finding
        do {
            var root = Self.cacheRoot
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            var properties = URLResourceValues()
            properties.isExcludedFromBackup = true
            try? root.setResourceValues(properties)
            let window = GeofabrikExtracts.Window(south: max(-90, candidate.latitude - 0.001),
                                                   west: max(-180, candidate.longitude - 0.001),
                                                   north: min(90, candidate.latitude + 0.001),
                                                   east: min(180, candidate.longitude + 0.001))
            let source = GeofabrikExtracts()
            let regions = try await source.extracts(covering: [window], indexDirectory: root, record: { _ in })
            guard let region = regions.compactMap({ $0 }).first else { throw URLError(.resourceUnavailable) }
            let url = try await source.backgroundURL(for: region)
            let task = downloadDriver().session.downloadTask(with: url)
            task.taskDescription = region.id
            UserDefaults.standard.set(region.id, forKey: DownloadDriver.regionKey)
            status = .downloading(0, 0)
            task.resume()
        } catch {
            status = Self.hasCachedExtract() ? .ready : .failed
        }
    }
}

private final class DownloadDriver: NSObject, URLSessionDownloadDelegate {
    enum Event: Sendable {
        case progress(Int64, Int64), saved, failed, backgroundEventsFinished
    }

    static let regionKey = "osmBackgroundExtract"
    let directory: URL
    let report: @Sendable (Event) -> Void

    init(directory: URL, report: @escaping @Sendable (Event) -> Void) {
        self.directory = directory
        self.report = report
    }

    lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.background(withIdentifier: OSMPreparation.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        report(.progress(totalBytesWritten, totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        do {
            guard let id = downloadTask.taskDescription ?? UserDefaults.standard.string(forKey: Self.regionKey)
            else { throw URLError(.cannotDecodeRawData) }
            let destination = try GeofabrikExtracts.extractFile(id, in: directory)
            try GeofabrikExtracts.saveDownload(location, response: downloadTask.response, to: destination)
            report(.saved)
        } catch {
            report(.failed)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil { report(.failed) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        report(.backgroundEventsFinished)
    }
}
