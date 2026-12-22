import Foundation
import Virtualization

/// Jet's agent inside a gbox (Resources/gbox-agent.py): where it listens, and
/// how it gets there.
@MainActor
enum GBoxAgent {
    nonisolated static let port: UInt32 = 7040
    nonisolated static let installPort: UInt32 = 7041

    /// Typed once in the gbox's own terminal. It asks the Mac for the agent.
    static let setup = "python3 -c 'import socket;s=socket.socket(40);s.connect((2,\(installPort)));exec(s.makefile().read())'"

    static func installer() -> VZVirtioSocketListener {
        let listener = VZVirtioSocketListener()
        listener.delegate = Handing.shared
        return listener
    }

    /// Hands the agent, with what installs it, to whoever in there asks.
    private final class Handing: NSObject, VZVirtioSocketListenerDelegate {
        static let shared = Handing()

        func listener(
            _ listener: VZVirtioSocketListener, shouldAcceptNewConnection connection: VZVirtioSocketConnection,
            from socketDevice: VZVirtioSocketDevice
        ) -> Bool {
            guard let url = Bundle.module.url(forResource: "gbox-agent", withExtension: "py"),
                  let agent = try? Data(contentsOf: url) else { return false }
            let script = """
            import base64
            source = base64.b64decode("\(agent.base64EncodedString())")
            exec(compile(source, "agent", "exec"), {"__name__": "install", "SOURCE": source})
            """
            DispatchQueue.global().async {
                _ = Control.write(Data(script.utf8), to: connection.fileDescriptor)
                connection.close()
            }
            return true
        }
    }
}
