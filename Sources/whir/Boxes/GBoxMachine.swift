import Foundation
import Virtualization

/// How a gbox is made. Jet runs one in a pane and `whir-box` in a window of its
/// own, so the two share this file.
struct GBoxConfig: Codable {
    var cpus: Int
    var memory: Int
    var iso: String?
    var folder: String?
}

enum GBoxMachine {
    static func configuration(_ config: GBoxConfig, in folder: URL) throws -> VZVirtualMachineConfiguration {
        let made = VZVirtualMachineConfiguration()
        made.cpuCount = config.cpus
        made.memorySize = UInt64(config.memory) << 20

        let platform = VZGenericPlatformConfiguration()
        let identity = folder.appendingPathComponent("machine")
        if let data = try? Data(contentsOf: identity), let kept = VZGenericMachineIdentifier(dataRepresentation: data) {
            platform.machineIdentifier = kept
        } else {
            try platform.machineIdentifier.dataRepresentation.write(to: identity)
        }
        made.platform = platform

        // What the firmware remembers, such as what to boot.
        let variables = folder.appendingPathComponent("efi")
        let loader = VZEFIBootLoader()
        loader.variableStore = FileManager.default.fileExists(atPath: variables.path)
            ? VZEFIVariableStore(url: variables) : try VZEFIVariableStore(creatingVariableStoreAt: variables)
        made.bootLoader = loader

        let disk = try VZDiskImageStorageDeviceAttachment(
            url: folder.appendingPathComponent("disk.img"), readOnly: false, cachingMode: .cached, synchronizationMode: .fsync
        )
        var storage: [VZStorageDeviceConfiguration] = [VZVirtioBlockDeviceConfiguration(attachment: disk)]
        if let iso = config.iso {
            let disc = try VZDiskImageStorageDeviceAttachment(url: URL(fileURLWithPath: iso), readOnly: true)
            storage.append(VZUSBMassStorageDeviceConfiguration(attachment: disc))
        }
        made.storageDevices = storage

        let network = VZVirtioNetworkDeviceConfiguration()
        network.attachment = VZNATNetworkDeviceAttachment()
        let address = folder.appendingPathComponent("address")
        if let kept = (try? String(contentsOf: address, encoding: .utf8)).flatMap(VZMACAddress.init(string:)) {
            network.macAddress = kept
        } else {
            try network.macAddress.string.write(to: address, atomically: true, encoding: .utf8)
        }
        made.networkDevices = [network]

        let graphics = VZVirtioGraphicsDeviceConfiguration()
        graphics.scanouts = [VZVirtioGraphicsScanoutConfiguration(widthInPixels: 1920, heightInPixels: 1200)]
        made.graphicsDevices = [graphics]
        made.keyboards = [VZUSBKeyboardConfiguration()]
        made.pointingDevices = [VZUSBScreenCoordinatePointingDeviceConfiguration()]
        made.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
        made.memoryBalloonDevices = [VZVirtioTraditionalMemoryBalloonDeviceConfiguration()]

        let sound = VZVirtioSoundDeviceConfiguration()
        let speakers = VZVirtioSoundDeviceOutputStreamConfiguration()
        speakers.sink = VZHostAudioOutputStreamSink()
        sound.streams = [speakers]
        made.audioDevices = [sound]

        // Copy and paste, once the system inside has spice-vdagent.
        let console = VZVirtioConsoleDeviceConfiguration()
        let port = VZVirtioConsolePortConfiguration()
        port.name = VZSpiceAgentPortAttachment.spiceAgentPortName
        port.attachment = VZSpiceAgentPortAttachment()
        console.ports[0] = port
        made.consoleDevices = [console]

        // How Jet talks to its agent inside, without a network.
        made.socketDevices = [VZVirtioSocketDeviceConfiguration()]

        // The folder, as a file system called `jet`.
        if let path = config.folder {
            let share = VZVirtioFileSystemDeviceConfiguration(tag: "jet")
            share.share = VZSingleDirectoryShare(directory: VZSharedDirectory(url: URL(fileURLWithPath: path), readOnly: false))
            made.directorySharingDevices = [share]
        }
        try made.validate()
        return made
    }
}
