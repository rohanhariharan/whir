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
            var terminal: GhosttyTerminal?
            return ghostty_snapshot_decoder_decode(decoder, &terminal) == GHOSTTY_SUCCESS ? terminal : nil
        }
    }

    /// The same, as near as escape sequences can say it, which any version of
    /// the library can read.
    func sequences() -> [UInt8] {
        var formatter: GhosttyFormatter?
        guard let terminal, ghostty_formatter_terminal_new(nil, &formatter, terminal) == GHOSTTY_SUCCESS, let formatter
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
