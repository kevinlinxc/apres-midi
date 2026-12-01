import CoreBluetooth
import Foundation
import Observation

/// Connects directly to Bluetooth LE MIDI instruments (like the Roland FP-30X) with CoreBluetooth
/// and decodes their MIDI stream. No pairing in the Settings app is needed.
@Observable
final class BLEMIDIManager: NSObject {
    static let midiService = CBUUID(string: "03B80E5A-EDE8-4B33-A751-6CE34EC4C700")
    static let midiCharacteristic = CBUUID(string: "7772E5DB-3868-4112-A1A9-F2669D106BF3")
    private static let lastDeviceKey = "BLEMIDI.lastPeripheral"

    struct Device: Identifiable, Hashable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    private(set) var devices: [Device] = []
    private(set) var isScanning = false
    private(set) var connectedDevice: Device?
    private(set) var connectingID: UUID?
    private(set) var status = "Bluetooth starting…"

    /// Called on the main thread (the central uses the main queue).
    @ObservationIgnored var onEvent: (@MainActor (MIDIEvent) -> Void)?
    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripherals: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var connectedPeripheral: CBPeripheral?
    @ObservationIgnored private var parser = BLEMIDIParser()
    @ObservationIgnored private var wantsScan = false

    /// Creating the central triggers the Bluetooth permission prompt, so do it lazily.
    func start() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func startScan() {
        start()
        wantsScan = true
        guard let central, central.state == .poweredOn else { return }
        devices.removeAll { $0.id != connectedDevice?.id }
        central.scanForPeripherals(withServices: [Self.midiService],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        isScanning = true
        status = "Scanning for Bluetooth MIDI…"
        // Also surface instruments the system already has a link to.
        for peripheral in central.retrieveConnectedPeripherals(withServices: [Self.midiService]) {
            remember(peripheral, rssi: 0)
        }
    }

    func stopScan() {
        wantsScan = false
        central?.stopScan()
        isScanning = false
    }

    func connect(_ device: Device) {
        guard let central, let peripheral = peripherals[device.id] else { return }
        if let current = connectedPeripheral, current.identifier != device.id {
            central.cancelPeripheralConnection(current)
        }
        connectingID = device.id
        status = "Connecting to \(device.name)…"
        central.connect(peripheral, options: nil)
    }

    func disconnect() {
        guard let central, let peripheral = connectedPeripheral else { return }
        UserDefaults.standard.removeObject(forKey: Self.lastDeviceKey)
        central.cancelPeripheralConnection(peripheral)
    }

    private func remember(_ peripheral: CBPeripheral, rssi: Int) {
        peripherals[peripheral.identifier] = peripheral
        let name = peripheral.name ?? "MIDI device"
        if let index = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[index].name = name
            if rssi != 0 { devices[index].rssi = rssi }
        } else {
            devices.append(Device(id: peripheral.identifier, name: name, rssi: rssi))
        }
    }

    private func reconnectToLastDevice() {
        guard let central,
              let string = UserDefaults.standard.string(forKey: Self.lastDeviceKey),
              let id = UUID(uuidString: string),
              let peripheral = central.retrievePeripherals(withIdentifiers: [id]).first else { return }
        remember(peripheral, rssi: 0)
        connectingID = id
        status = "Reconnecting to \(peripheral.name ?? "last device")…"
        central.connect(peripheral, options: nil)
    }
}

extension BLEMIDIManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            status = "Bluetooth ready"
            reconnectToLastDevice()
            if wantsScan { startScan() }
        case .unauthorized: status = "Bluetooth permission denied (Settings › Privacy › Bluetooth)"
        case .poweredOff: status = "Bluetooth is off"
        case .unsupported: status = "Bluetooth LE not supported here (Simulator?)"
        default: status = "Bluetooth unavailable"
        }
        if central.state != .poweredOn { isScanning = false }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        remember(peripheral, rssi: RSSI.intValue)
        if let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String,
           let index = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            devices[index].name = localName
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedPeripheral = peripheral
        peripheral.delegate = self
        peripheral.discoverServices([Self.midiService])
        status = "Connected, discovering MIDI service…"
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connectingID = nil
        status = "Couldn't connect: \(error?.localizedDescription ?? "unknown error")"
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == connectedPeripheral?.identifier else { return }
        connectedPeripheral = nil
        connectedDevice = nil
        connectingID = nil
        parser = BLEMIDIParser()
        if error != nil, UserDefaults.standard.string(forKey: Self.lastDeviceKey) != nil {
            status = "Connection lost, retrying…"
            central.connect(peripheral, options: nil)   // pending connect, completes when the piano is back
            connectingID = peripheral.identifier
        } else {
            status = "Disconnected"
        }
    }
}

extension BLEMIDIManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.midiService }) else {
            status = "Device has no MIDI service"
            return
        }
        peripheral.discoverCharacteristics([Self.midiCharacteristic], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.midiCharacteristic }) else {
            status = "MIDI characteristic missing"
            return
        }
        // Subscribing triggers the BLE MIDI bonding handshake on most instruments.
        peripheral.setNotifyValue(true, for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            status = "Subscribe failed: \(error.localizedDescription)"
            return
        }
        let name = peripheral.name ?? "MIDI device"
        connectedDevice = devices.first(where: { $0.id == peripheral.identifier }) ?? Device(id: peripheral.identifier, name: name, rssi: 0)
        connectingID = nil
        status = "Connected to \(connectedDevice?.name ?? name)"
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastDeviceKey)
        if isScanning { stopScan() }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value else { return }
        let events = parser.parse(data)
        guard let onEvent, !events.isEmpty else { return }
        MainActor.assumeIsolated { events.forEach(onEvent) }
    }
}
