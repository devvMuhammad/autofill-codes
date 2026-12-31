import CoreBluetooth
import CryptoKit
import Foundation

/// Advertise only a generic service. A separate read is available during
/// explicit setup for the temporary public key, local name and channel.
@MainActor final class NearbyReceiver: NSObject, @preconcurrency CBPeripheralManagerDelegate {
    static let serviceID = CBUUID(string: "E543BF73-EF04-443B-B556-1506041A4D67")
    static let channelID = CBUUID(string: "680F56C4-1B77-4A69-A4D3-B8E43DCCFBF7")
    static let setupID = CBUUID(string: "6CBE75BB-E336-4386-BABD-E20CDF0D78E4")
    enum Status: String {
        case off = "Off", starting = "Starting", ready = "Ready", disabled = "Turn on Bluetooth"
        case denied = "Allow Bluetooth in System Settings", failed = "Unavailable"
    }
    var onStatus: ((Status) -> Void)?
    var onChannel: ((ShareChannel) -> Void)?
    private var manager: CBPeripheralManager?
    private var key: Data?
    private var setup: (host:String, publicKey:Data)?
    private var psm: CBL2CAPPSM?
    private var retry: Task<Void,Never>?
    private var publishing = false
    private var reply: (central: UUID, field: CBUUID, bytes: Data)?

    static func descriptor(key: Data, psm: UInt16) -> Data? {
        guard key.count == 32, psm != 0 else { return nil }
        let plain = Data([1, UInt8(psm >> 8), UInt8(psm & 255)])
        return try? AES.GCM.seal(plain, using: SymmetricKey(data: key),
                                 authenticating: Data("Codes Bluetooth v1".utf8)).combined
    }

    func start(key: Data) {
        guard key.count == 32 else { return stop() }
        if self.key != key { reply = nil }
        self.key = key
        activate()
    }

    static func pairingDescriptor(_ host: String, publicKey: Data, psm: UInt16) -> Data? {
        guard psm > 0, psm <= 255, publicKey.count == 91,
              host.range(of: "^[a-zA-Z0-9-]{1,63}$",options:.regularExpression) != nil else { return nil }
        return Data([1,UInt8(psm)]) + publicKey + Data(host.utf8)
    }

    func beginSetup(host: String, publicKey: Data) {
        setup = (host,publicKey)
        activate()
    }

    func hideSetup() {
        setup = nil
        reply = nil
    }

    private func activate() {
        guard manager == nil else { return }
        onStatus?(.starting)
        manager = CBPeripheralManager(delegate: self, queue: .main,
            options: [CBPeripheralManagerOptionShowPowerAlertKey:false])
    }

    func stop() {
        retry?.cancel()
        retry = nil
        if let manager {
            manager.delegate = nil
            if manager.state == .poweredOn {
                manager.stopAdvertising()
                manager.removeAllServices()
                if let psm { manager.unpublishL2CAPChannel(psm) }
            }
        }
        manager = nil
        publishing = false
        psm = nil
        reply = nil
        setup = nil
        key = nil
        onStatus?(.off)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        switch peripheral.state {
        case .poweredOn:
            guard !publishing && psm == nil else { return }
            publishing = true
            onStatus?(.starting)
            // App-layer AES-GCM protects every frame even without an OS bond.
            peripheral.publishL2CAPChannel(withEncryption: false)
        case .poweredOff, .resetting, .unknown:
            psm = nil
            publishing = false
            reply = nil
            onStatus?(peripheral.state == .poweredOff ? .disabled : .starting)
        case .unauthorized: onStatus?(.denied)
        default: onStatus?(.failed)
        }
    }

    private func failed() {
        onStatus?(.failed)
        retry?.cancel()
        retry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 12_000_000_000) } catch { return }
            guard let self else { return }
            let setup = self.setup, key = self.key
            self.stop()
            if let key { self.start(key: key) }
            if let setup { self.beginSetup(host:setup.host,publicKey:setup.publicKey) }
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didPublishL2CAPChannel psm: CBL2CAPPSM, error: Error?) {
        guard peripheral === manager else { return }
        publishing = false
        guard error == nil, psm != 0 else { return failed() }
        self.psm = psm
        let service = CBMutableService(type: Self.serviceID, primary: true)
        service.characteristics = [Self.channelID,Self.setupID].map {
            CBMutableCharacteristic(type:$0,properties:.read,value:nil,permissions:.readable)
        }
        peripheral.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheral === manager, service.uuid == Self.serviceID else { return }
        guard error == nil else { return failed() }
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey:[Self.serviceID]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        guard peripheral === manager else { return }
        if error == nil { onStatus?(.ready) } else { failed() }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        guard peripheral === manager, let psm else {
            peripheral.respond(to: request, withResult: .requestNotSupported)
            return
        }
        let field = request.characteristic.uuid
        if request.offset == 0 {
            let data: Data?
            if field == Self.channelID, let key {
                data = Self.descriptor(key:key,psm:psm)
            } else if field == Self.setupID, let setup {
                data = Self.pairingDescriptor(setup.host,publicKey:setup.publicKey,psm:psm)
            } else { data = nil }
            guard let data else {
                peripheral.respond(to:request,withResult:.readNotPermitted)
                return
            }
            reply = (request.central.identifier,field,data)
        }
        guard let reply, reply.central == request.central.identifier, reply.field == field,
              request.offset <= reply.bytes.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = reply.bytes.dropFirst(request.offset)
        peripheral.respond(to: request, withResult: .success)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel else { return }
        guard peripheral === manager, channel.psm == psm, key != nil || setup != nil, error == nil, let onChannel else {
            channel.inputStream?.close()
            channel.outputStream?.close()
            return
        }
        onChannel(ShareChannel(channel))
    }
}
