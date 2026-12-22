import GtkBackend
import SwiftCrossUI

/// Jet's own colours, copied from the Mac's Theme.swift until the two share it.
enum Colors {
    static func hex(_ value: Int) -> Color {
        Color(red: Double(value >> 16 & 0xff) / 255, green: Double(value >> 8 & 0xff) / 255, blue: Double(value & 0xff) / 255)
    }
    static let chrome = hex(0xefede8)
    static let pane = hex(0xfdfcfa)
    static let selected = hex(0xdbd8d0)
    static let ink = hex(0x1d1d1f)
    static let secondary = hex(0x5f5d58)
}

/// The window's shape and nothing more: a sidebar and one pane, neither working.
struct JetWindow: View {
    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text("jet").foregroundColor(Colors.secondary).padding(.horizontal, 8)
                HStack {
                    Text("shell").foregroundColor(Colors.ink)
                    Spacer()
                }
                .padding(8)
                .background(Colors.selected)
                .cornerRadius(7)
                Spacer()
            }
            .frame(width: 200)

            VStack(alignment: .leading) {
                HStack {
                    Text("shell").foregroundColor(Colors.ink)
                    Text("~").foregroundColor(Colors.secondary)
                    Spacer()
                }
                TerminalPane()
            }
            .padding(14)
            .background(Colors.pane)
            .cornerRadius(10)
        }
        .padding(8)
        .background(Colors.chrome)
    }
}

@main
struct JetApp: App {
    var body: some Scene {
        WindowGroup("Jet") { JetWindow() }
            .defaultSize(width: 980, height: 620)
    }
}

