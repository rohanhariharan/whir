import Foundation

/// What a program prints, as the lines somebody would have read: no colours, and
/// a progress bar is the one line it ended as. Between commands it is closed, so
/// prompts and typing stay out, as long as the shell says when that is.
struct PlainOutput {
    /// A command is running, or the shell never says.
    private(set) var isOpen: Bool
    private var out: [UInt8] = []
    private var line: [Unicode.Scalar] = []
    private var cursor = 0
    /// How this line looked when it was handed over unfinished.
    private var shown: [Unicode.Scalar] = []
    /// A full-screen program has the terminal, and has no lines.
    private var isFullScreen = false

    private enum State { case ground, escape, skipOne, csi, osc, string }
    private var state = State.ground
    private var inString = false
    private var sequence: [UInt8] = []
    private var scalar: UInt32 = 0
    private var missing = 0

    /// Nobody writes a line longer than this, but a program might never end one.
    private static let longest = 64 * 1024
    /// Comes before the mark zsh puts after output that doesn't end its line.
    static let endMark = "7777;whir-end"

    init(isOpen: Bool) { self.isOpen = isOpen }

    /// What is on the cursor's line already.
    init(continuing line: String) {
        isOpen = true
        self.line = Array(line.unicodeScalars)
        cursor = self.line.count
        shown = self.line
    }

    var count: Int { out.count }

    /// Everything finished so far, once.
    mutating func take() -> [UInt8] {
        defer { out = [] }
        return out
    }

    /// Hand over the line as it stands, for someone watching.
    mutating func showUnfinished() {
        guard line.count > shown.count, line.starts(with: shown) else { return }
        append(line[shown.count...])
        shown = line
    }

    mutating func read<Bytes: Sequence>(_ bytes: Bytes) where Bytes.Element == UInt8 {
        for byte in bytes { read(byte) }
    }

    /// The command is over, whether or not it ended its line.
    mutating func close() {
        if line.contains(where: { $0 != " " }) || !shown.isEmpty { endLine() } else { clear() }
        isOpen = false
    }

    private mutating func read(_ byte: UInt8) {
        switch state {
        case .ground:
            if missing > 0 {
                if byte & 0xC0 == 0x80 {
                    scalar = scalar << 6 | UInt32(byte & 0x3F)
                    missing -= 1
                    if missing == 0 { put(Unicode.Scalar(scalar) ?? "\u{FFFD}") }
                    return
                }
                missing = 0
                put("\u{FFFD}")
            }
            switch byte {
            case 0x1B: state = .escape
            case 0x0A: if isWriting { endLine() }
            case 0x0D: cursor = 0
            case 0x08: cursor = max(0, cursor - 1)
            case 0x09: put("\t")
            case 0x20..<0x7F: put(Unicode.Scalar(byte))
            case 0xC2...0xDF: (scalar, missing) = (UInt32(byte & 0x1F), 1)
            case 0xE0...0xEF: (scalar, missing) = (UInt32(byte & 0x0F), 2)
            case 0xF0...0xF4: (scalar, missing) = (UInt32(byte & 0x07), 3)
            case 0x80...: put("\u{FFFD}")
            default: break
            }
        case .escape:
            if inString {
                inString = false
                if byte == 0x5C { return endString() }
                sequence = []
            }
            switch byte {
            case 0x5B: (state, sequence) = (.csi, [])
            case 0x5D: (state, sequence) = (.osc, [])
            case 0x50, 0x58, 0x5E, 0x5F: state = .string
            case 0x20...0x2F: state = .skipOne
            case 0x1B: break
            default: state = .ground
            }
        case .skipOne: if !(0x20...0x2F).contains(byte) { state = .ground }
        case .csi:
            switch byte {
            case 0x1B: state = .escape
            case 0x40...0x7E:
                state = .ground
                control(byte)
            case 0x20...0x3F: if sequence.count < 64 { sequence.append(byte) }
            default: break
            }
        case .osc, .string:
            switch byte {
            case 0x1B:
                inString = true
                state = .escape
            case 0x07: endString()
            case 0x18, 0x1A: (state, sequence) = (.ground, [])
            default: if state == .osc, sequence.count < 64 { sequence.append(byte) }
            }
        }
    }

    private mutating func endString() {
        state = .ground
        let said = String(decoding: sequence, as: UTF8.self)
        sequence = []
        if said == "133;C" || said.hasPrefix("133;C;") {
            clear()
            isOpen = true
        } else if said == "133;D" || said.hasPrefix("133;D;") || said == Self.endMark {
            if isOpen { close() }
        }
    }

    private mutating func control(_ final: UInt8) {
        let words = String(decoding: sequence, as: UTF8.self)
        if final == 0x68 || final == 0x6C {
            guard words.hasPrefix("?"), words.dropFirst().split(separator: ";").contains(where: { ["47", "1047", "1049"].contains($0) }) else { return }
            isFullScreen = final == 0x68
            if isFullScreen, isOpen, line.contains(where: { $0 != " " }) { endLine() } else { clear() }
            return
        }
        guard isWriting else { return }
        let number = min(Int(words.split(separator: ";").first ?? "") ?? 0, 1000)
        switch final {
        case 0x43: cursor += max(1, number)
        case 0x44: cursor = max(0, cursor - max(1, number))
        case 0x47: cursor = max(1, number) - 1
        case 0x48, 0x66: if line.contains(where: { $0 != " " }) { endLine() } else { cursor = 0 }
        case 0x4A, 0x4B:
            if number >= 2 { line = [] }
            else if number == 0, cursor < line.count { line.removeLast(line.count - cursor) }
        default: break
        }
    }

    private var isWriting: Bool { isOpen && !isFullScreen }

    private mutating func put(_ scalar: Unicode.Scalar) {
        guard isWriting else { return }
        if cursor < line.count { line[cursor] = scalar } else {
            while line.count < cursor { line.append(" ") }
            line.append(scalar)
        }
        cursor += 1
        if line.count >= Self.longest { endLine() }
    }

    private mutating func endLine() {
        if shown.isEmpty || line.starts(with: shown) { append(line[shown.count...]) } else {
            // It was drawn over after somebody had seen it.
            out.append(0x0A)
            append(line[...])
        }
        out.append(0x0A)
        clear()
    }

    private mutating func clear() {
        line.removeAll(keepingCapacity: true)
        shown = []
        cursor = 0
    }

    private mutating func append(_ part: ArraySlice<Unicode.Scalar>) {
        for scalar in part {
            if scalar.isASCII { out.append(UInt8(scalar.value)) } else { out.append(contentsOf: UTF8.encode(scalar)!) }
        }
    }
}
