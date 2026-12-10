@preconcurrency import CoreBluetooth
import SwiftUI
import UIKit

@MainActor
final class BluetoothProbe: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    struct Device: Identifiable {
        let id: UUID
        let name: String
        let signal: Int
        let connectable: Bool
        let advertisedServices: [String]

        var matchesDisplay: Bool {
            let upperName = name.uppercased()
            return upperName.contains("BAFANG") || upperName.contains("C271")
        }
    }

    @Published private(set) var status = "Tap Scan to find nearby Bluetooth devices."
    @Published private(set) var devices: [Device] = []
    @Published private(set) var scanning = false
    @Published private(set) var selected: Device?
    @Published private(set) var connected = false
    @Published private(set) var disconnecting = false
    @Published private(set) var inventoryReady = false
    @Published private(set) var reading = false
    @Published private(set) var listening = false
    @Published private(set) var lines: [String] = []

    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var active: CBPeripheral?
    private var scanRequested = false
    private var scanTimeout: Task<Void, Never>?
    private var connectionTimeout: Task<Void, Never>?
    private var readTimeout: Task<Void, Never>?
    private var listenTimeout: Task<Void, Never>?
    private var servicesPending: Set<ObjectIdentifier> = []
    private var pendingReads: [CBCharacteristic] = []
    private var currentRead: CBCharacteristic?
    private var timedOutRead: CBCharacteristic?
    private var subscriptions: [CBCharacteristic] = []
    private var pendingSubscriptionChanges: Set<ObjectIdentifier> = []
    private var notificationTimes: [ObjectIdentifier: TimeInterval] = [:]
    private var suppressedUpdates = 0
    private var droppedLines = 0
    private var startTime = ProcessInfo.processInfo.systemUptime

    var inspectionAvailable: Bool {
        connected && inventoryReady && !disconnecting
    }

    var canRead: Bool {
        inspectionAvailable && !reading && !listening && subscriptions.isEmpty && pendingSubscriptionChanges.isEmpty &&
            timedOutRead == nil && characteristics.contains { $0.properties.contains(.read) && canInspect($0) }
    }

    var canListen: Bool {
        inspectionAvailable && !reading && !listening && subscriptions.isEmpty && pendingSubscriptionChanges.isEmpty &&
            characteristics.contains { !$0.properties.intersection([.notify, .indicate]).isEmpty && canInspect($0) }
    }

    private var characteristics: [CBCharacteristic] {
        active?.services?.flatMap { $0.characteristics ?? [] } ?? []
    }

    func scan() {
        guard active == nil, !scanning else { return }
        scanRequested = true
        if let central {
            centralManagerDidUpdateState(central)
        } else {
            status = "Starting Bluetooth…"
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func stopScan() {
        scanRequested = false
        scanTimeout?.cancel()
        guard scanning else { return }
        central?.stopScan()
        scanning = false
        status = devices.isEmpty ? "No devices found. Check that the display is on." : "Select a device to connect."
        log("SCAN stopped, \(devices.count) devices found")
    }

    func connect(_ device: Device) {
        guard device.connectable, active == nil, let central, central.state == .poweredOn,
              let peripheral = peripherals[device.id] else { return }
        stopScan()
        selected = device
        active = peripheral
        peripheral.delegate = self
        status = "Connecting to \(device.name)…"
        log("CONNECT \(device.name), advertised services: \(device.advertisedServices.joined(separator: ", "))")
        central.connect(peripheral)
        connectionTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, !self.connected else { return }
            self.log("CONNECT timed out")
            self.disconnect()
        }
    }

    func disconnect() {
        guard let active, !disconnecting else { return }
        disconnecting = true
        status = connected ? "Disconnecting…" : "Cancelling connection…"
        central?.cancelPeripheralConnection(active)
    }

    func readValues() {
        guard canRead else { return }
        pendingReads = characteristics.filter { $0.properties.contains(.read) && canInspect($0) }
        reading = true
        log("READ started, \(pendingReads.count) characteristics")
        readNext()
    }

    func listen() {
        guard canListen, let active else { return }
        subscriptions = characteristics.filter {
            !$0.properties.intersection([.notify, .indicate]).isEmpty && canInspect($0)
        }
        listening = true
        suppressedUpdates = 0
        notificationTimes = [:]
        log("LISTEN started, \(subscriptions.count) characteristics, up to 30 seconds")
        for characteristic in subscriptions {
            pendingSubscriptionChanges.insert(ObjectIdentifier(characteristic))
            active.setNotifyValue(true, for: characteristic)
        }
        listenTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.stopListening()
        }
    }

    func stopListening() {
        guard listening else { return }
        listenTimeout?.cancel()
        listening = false
        // Finish pending enables before asking Core Bluetooth to disable them.
        for characteristic in subscriptions where !pendingSubscriptionChanges.contains(ObjectIdentifier(characteristic)) {
            disableUpdates(for: characteristic)
        }
        log("LISTEN stopped, \(suppressedUpdates) high-frequency updates omitted")
    }

    func exportLog() -> String {
        var header = "Bafang BLE Probe 1.0 | iOS \(UIDevice.current.systemVersion)"
        if droppedLines > 0 { header += "\n\(droppedLines) older log lines omitted" }
        return ([header] + lines).joined(separator: "\n")
    }

    func clearLog() {
        lines = []
        droppedLines = 0
        startTime = ProcessInfo.processInfo.systemUptime
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            guard scanRequested, !scanning, active == nil else { return }
            devices = []
            peripherals = [:]
            scanning = true
            status = "Scanning for nearby devices…"
            log("SCAN started")
            central.scanForPeripherals(withServices: nil)
            scanTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                self?.stopScan()
            }
        case .resetting:
            stopScan()
            resetConnection()
            status = "Bluetooth is resetting. Try scanning again."
        case .unknown:
            status = "Waiting for Bluetooth…"
        default:
            stopScan()
            resetConnection()
            switch central.state {
            case .poweredOff: status = "Turn on Bluetooth in Settings, then tap Scan."
            case .unauthorized: status = "Allow Bluetooth for Bafang BLE Probe in iPhone Settings."
            case .unsupported: status = "Bluetooth LE is unavailable on this device."
            default: status = "Bluetooth is unavailable."
            }
            log(status)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard scanning else { return }
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let device = Device(
            id: peripheral.identifier,
            name: (name?.isEmpty == false ? name : nil) ?? "Unnamed device",
            signal: RSSI.intValue,
            connectable: advertisementData[CBAdvertisementDataIsConnectable] as? Bool ?? true,
            advertisedServices: (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map(\.uuidString)
        )
        peripherals[device.id] = peripheral
        devices.removeAll { $0.id == device.id }
        devices.append(device)
        devices.sort {
            if $0.matchesDisplay != $1.matchesDisplay { return $0.matchesDisplay }
            let firstSignal = $0.signal == 127 ? Int.min : $0.signal
            let secondSignal = $1.signal == 127 ? Int.min : $1.signal
            return firstSignal > secondSignal
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === active, !disconnecting else { return }
        connectionTimeout?.cancel()
        connected = true
        status = "Connected. Discovering services…"
        log("CONNECT succeeded")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === active else { return }
        status = disconnecting ? "Connection cancelled." : "Couldn’t connect. You can try again."
        log("CONNECT ended: \(error?.localizedDescription ?? status)")
        resetConnection()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === active else { return }
        status = error == nil ? "Disconnected." : "Connection lost. You can try again."
        log("DISCONNECT \(error?.localizedDescription ?? "")")
        resetConnection()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === active, !disconnecting else { return }
        if let error { log("DISCOVER services: \(error.localizedDescription)") }
        let services = peripheral.services ?? []
        servicesPending = Set(services.map(ObjectIdentifier.init))
        for service in services {
            log("SERVICE \(service.uuid.uuidString)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
        finishInventoryIfReady()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === active, !disconnecting else { return }
        if let error { log("DISCOVER \(service.uuid.uuidString): \(error.localizedDescription)") }
        for characteristic in service.characteristics ?? [] {
            let properties: [(CBCharacteristicProperties, String)] = [
                (.read, "read"), (.notify, "notify"), (.indicate, "indicate"),
                (.write, "write"), (.writeWithoutResponse, "writeWithoutResponse"),
                (.broadcast, "broadcast"), (.authenticatedSignedWrites, "authenticatedSignedWrites"),
                (.extendedProperties, "extended"), (.notifyEncryptionRequired, "notifyEncryptionRequired"),
                (.indicateEncryptionRequired, "indicateEncryptionRequired")
            ]
            let labels = properties.compactMap { characteristic.properties.contains($0.0) ? $0.1 : nil }
            log("CHAR \(address(characteristic)) [\(labels.joined(separator: ", "))]")
        }
        servicesPending.remove(ObjectIdentifier(service))
        finishInventoryIfReady()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === active, !disconnecting, canInspect(characteristic) else { return }
        if characteristic === currentRead {
            readTimeout?.cancel()
            logValue("READ", characteristic, error: error)
            currentRead = nil
            readNext()
        } else if characteristic === timedOutRead {
            logValue("LATE READ", characteristic, error: error)
            timedOutRead = nil
            // The underlying GATT operation has now completed and can be retried.
            inventoryReady = true
        } else if listening && subscriptions.contains(where: { $0 === characteristic }) {
            let now = ProcessInfo.processInfo.systemUptime
            let id = ObjectIdentifier(characteristic)
            if error == nil, let last = notificationTimes[id], now - last < 0.5 {
                suppressedUpdates += 1
                return
            }
            notificationTimes[id] = now
            logValue("UPDATE", characteristic, error: error)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === active, !disconnecting else { return }
        pendingSubscriptionChanges.remove(ObjectIdentifier(characteristic))
        if let error {
            log("SUBSCRIBE \(address(characteristic)): \(error.localizedDescription)")
            if !characteristic.isNotifying { subscriptions.removeAll { $0 === characteristic } }
        } else {
            log("SUBSCRIBE \(address(characteristic)): \(characteristic.isNotifying ? "on" : "off")")
            if !listening {
                if characteristic.isNotifying {
                    disableUpdates(for: characteristic)
                } else {
                    subscriptions.removeAll { $0 === characteristic }
                }
            }
        }
    }

    private func disableUpdates(for characteristic: CBCharacteristic) {
        guard characteristic.isNotifying, let active else {
            subscriptions.removeAll { $0 === characteristic }
            return
        }
        pendingSubscriptionChanges.insert(ObjectIdentifier(characteristic))
        active.setNotifyValue(false, for: characteristic)
    }

    private func readNext() {
        guard let active, !disconnecting else { return }
        guard !pendingReads.isEmpty else {
            reading = false
            log("READ finished")
            return
        }
        let characteristic = pendingReads.removeFirst()
        currentRead = characteristic
        active.readValue(for: characteristic)
        readTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, let characteristic = self.currentRead else { return }
            self.timedOutRead = characteristic
            self.currentRead = nil
            self.pendingReads = []
            self.reading = false
            self.log("READ timeout \(self.address(characteristic)); reconnect if further reads remain unavailable")
        }
    }

    private func finishInventoryIfReady() {
        guard servicesPending.isEmpty else { return }
        inventoryReady = true
        status = characteristics.isEmpty ? "Connected. No characteristics were discovered." : "Connected. Inspect values or listen for updates."
        log("DISCOVER finished, \(characteristics.count) characteristics")
    }

    private func resetConnection() {
        connectionTimeout?.cancel()
        readTimeout?.cancel()
        listenTimeout?.cancel()
        active?.delegate = nil
        active = nil
        selected = nil
        connected = false
        disconnecting = false
        inventoryReady = false
        servicesPending = []
        pendingReads = []
        currentRead = nil
        timedOutRead = nil
        subscriptions = []
        pendingSubscriptionChanges = []
        reading = false
        listening = false
    }

    private func canInspect(_ characteristic: CBCharacteristic) -> Bool {
        let uuid = characteristic.uuid.uuidString.lowercased()
        let shortUUID = uuid.hasPrefix("0000") && uuid.hasSuffix("-0000-1000-8000-00805f9b34fb")
            ? String(uuid.dropFirst(4).prefix(4)) : uuid
        return !["2a00", "2a23", "2a25"].contains(shortUUID)
    }

    private func address(_ characteristic: CBCharacteristic) -> String {
        "\(characteristic.service?.uuid.uuidString ?? "?")/\(characteristic.uuid.uuidString)"
    }

    private func logValue(_ event: String, _ characteristic: CBCharacteristic, error: Error?) {
        if let error {
            log("\(event) \(address(characteristic)): \(error.localizedDescription)")
            return
        }
        guard let value = characteristic.value else {
            log("\(event) \(address(characteristic)): no value")
            return
        }
        let hex = value.prefix(80).map { String(format: "%02X", Int($0)) }.joined(separator: " ")
        let suffix = value.count > 80 ? " …" : ""
        var decoded = ""
        if characteristic.service?.uuid == CBUUID(string: "180F"),
           characteristic.uuid == CBUUID(string: "2A19"), value.count == 1, let level = value.first, level <= 100 {
            decoded = " (standard Battery Level \(level)%)"
        }
        log("\(event) \(address(characteristic)) \(value.count) B: \(hex)\(suffix)\(decoded)")
    }

    private func log(_ message: String) {
        let elapsed = ProcessInfo.processInfo.systemUptime - startTime
        if lines.count == 800 {
            lines.removeFirst()
            droppedLines += 1
        }
        lines.append("\(String(format: "%7.2fs", elapsed))  \(message)")
    }
}
