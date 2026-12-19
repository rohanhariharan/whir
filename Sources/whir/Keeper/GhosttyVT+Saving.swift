import GhosttyVt

// A whole terminal as bytes: both its screens, its history, its modes, and even
// an escape sequence that had only half arrived.
extension GhosttyVT {
    /// Must come before any input, so nothing unfinished is missed.
    func keepUnfinishedInput() {
        var limit = 64 << 20
        ghostty_terminal_set(terminal, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &limit)
    }

    func save() -> [UInt8]? {
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard let terminal, ghostty_snapshot_encode_alloc(terminal, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes
        else { return nil }
        defer { ghostty_free(nil, bytes, count) }
        return Array(UnsafeBufferPointer(start: bytes, count: count))
    }

    static func restore(_ saved: ArraySlice<UInt8>) -> GhosttyTerminal? {
        saved.withUnsafeBufferPointer { saved in
            var decoder: GhosttySnapshotDecoder?
            guard ghostty_snapshot_decoder_new_buf(nil, &decoder, saved.baseAddress, saved.count) == GHOSTTY_SUCCESS
            else { return nil }
            defer { ghostty_snapshot_decoder_free(decoder) }
            ghostty_snapshot_decoder_set(decoder, GHOSTTY_SNAPSHOT_DECODER_OPT_KITTY_IMAGE_STORAGE_LIMIT, &imageLimit)
            var terminal: GhosttyTerminal?
            return ghostty_snapshot_decoder_decode(decoder, &terminal) == GHOSTTY_SUCCESS ? terminal : nil
        }
    }

    /// The same, as near as escape sequences can say it, which any version of
    /// the library can read.
    func sequences() -> [UInt8] { terminal.map { Self.sequences(of: $0) } ?? [] }

    /// The main screen's, even with a full-screen program over it: the library
    /// writes only the screen in front, so a copy leaves the program first.
    func mainScreen() -> [UInt8] {
        guard isFullScreen else { return sequences() }
        guard let saved = save(), let copy = Self.restore(saved[...]) else { return [] }
        defer { ghostty_terminal_free(copy) }
        let leave = Array("\u{1b}[?1049l".utf8)
        leave.withUnsafeBufferPointer { ghostty_terminal_vt_write(copy, $0.baseAddress, $0.count) }
        return Self.sequences(of: copy)
    }

    private static func sequences(of terminal: GhosttyTerminal) -> [UInt8] {
        var formatter: GhosttyFormatter?
        guard ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS, let formatter
        else { return [] }
        defer { ghostty_formatter_free(formatter) }
        var format = GHOSTTY_FORMATTER_FORMAT_VT
        // All but the palette, which would pin the colours of one theme.
        var extras = GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRAS_ALL) & ~GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRA_PALETTE)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EMIT, &format)
        ghostty_formatter_set(formatter, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras)
        var bytes: UnsafeMutablePointer<UInt8>?
        var count = 0
        guard ghostty_formatter_format_alloc(formatter, nil, &bytes, &count) == GHOSTTY_SUCCESS, let bytes else { return [] }
        defer { ghostty_free(nil, bytes, count) }
        return Array(UnsafeBufferPointer(start: bytes, count: count))
    }
}
