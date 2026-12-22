import Foundation
import GhosttyVt

// What the shared engine asks of the parts that only the Mac has so far:
// pictures in the terminal, and selecting with the pointer.

final class Picture {}
struct GridImage {}

extension GhosttyVT {
    static var imageLimit: UInt64 = 128 << 20
    static let placeholder: UInt32 = 0x10EEEE
    static let decodesPNG: Void = ()
    func allowImages() {}
    func advanceAnimations() -> Double? { nil }
    func images(
        in state: GhosttyRenderState, iterator: GhosttyRenderStateImageIterator, known: inout [UInt64: Picture]
    ) -> [GridImage] { [] }
}

final class PointerSelection {
    init(terminal: GhosttyTerminal) {}
    func close() {}
}
