const std = @import("std");

// Range facts from Unicode 17.0.0, enumerated locally with Python unicodedata.
// Keep the property version explicit when updating these two predicates.
fn isFormat(cp: u21) bool {
    return switch (cp) {
        0xad, 0x600...0x605, 0x61c, 0x6dd, 0x70f, 0x890...0x891, 0x8e2, 0x180e => true,
        0x200b...0x200f, 0x202a...0x202e, 0x2060...0x2064, 0x2066...0x206f, 0xfeff => true,
        0xfff9...0xfffb, 0x110bd, 0x110cd, 0x13430...0x1343f, 0x1bca0...0x1bca3 => true,
        0x1d173...0x1d17a, 0xe0001, 0xe0020...0xe007f => true,
        else => false,
    };
}

fn isPictograph(cp: u21) bool {
    return switch (cp) {
        0xa9, 0xae, 0x203c, 0x2049, 0x2122, 0x2139, 0x2194...0x2199, 0x21a9...0x21aa => true,
        0x231a...0x231b, 0x2328, 0x23cf, 0x23e9...0x23f3, 0x23f8...0x23fa, 0x24c2 => true,
        0x25aa...0x25ab, 0x25b6, 0x25c0, 0x25fb...0x25fe, 0x2600...0x2604, 0x260e, 0x2611 => true,
        0x2614...0x2615, 0x2618, 0x261d, 0x2620, 0x2622...0x2623, 0x2626, 0x262a => true,
        0x262e...0x262f, 0x2638...0x263a, 0x2640, 0x2642, 0x2648...0x2653, 0x265f...0x2660 => true,
        0x2663, 0x2665...0x2666, 0x2668, 0x267b, 0x267e...0x267f, 0x2692...0x2697, 0x2699 => true,
        0x269b...0x269c, 0x26a0...0x26a1, 0x26a7, 0x26aa...0x26ab, 0x26b0...0x26b1 => true,
        0x26bd...0x26be, 0x26c4...0x26c5, 0x26c8, 0x26ce...0x26cf, 0x26d1, 0x26d3...0x26d4 => true,
        0x26e9...0x26ea, 0x26f0...0x26f5, 0x26f7...0x26fa, 0x26fd, 0x2702, 0x2705 => true,
        0x2708...0x270d, 0x270f, 0x2712, 0x2714, 0x2716, 0x271d, 0x2721, 0x2728 => true,
        0x2733...0x2734, 0x2744, 0x2747, 0x274c, 0x274e, 0x2753...0x2755, 0x2757 => true,
        0x2763...0x2764, 0x2795...0x2797, 0x27a1, 0x27b0, 0x27bf, 0x2934...0x2935 => true,
        0x2b05...0x2b07, 0x2b1b...0x2b1c, 0x2b50, 0x2b55, 0x3030, 0x303d, 0x3297, 0x3299 => true,
        0x1f004, 0x1f02c...0x1f02f, 0x1f094...0x1f09f, 0x1f0af...0x1f0b0, 0x1f0c0 => true,
        0x1f0cf...0x1f0d0, 0x1f0f6...0x1f0ff, 0x1f170...0x1f171, 0x1f17e...0x1f17f, 0x1f18e => true,
        0x1f191...0x1f19a, 0x1f1ae...0x1f1e5, 0x1f201...0x1f20f, 0x1f21a, 0x1f22f => true,
        0x1f232...0x1f23a, 0x1f23c...0x1f23f, 0x1f249...0x1f25f, 0x1f266...0x1f321 => true,
        0x1f324...0x1f393, 0x1f396...0x1f397, 0x1f399...0x1f39b, 0x1f39e...0x1f3f0 => true,
        0x1f3f3...0x1f3f5, 0x1f3f7...0x1f3fa, 0x1f400...0x1f4fd, 0x1f4ff...0x1f53d => true,
        0x1f549...0x1f54e, 0x1f550...0x1f567, 0x1f56f...0x1f570, 0x1f573...0x1f57a, 0x1f587 => true,
        0x1f58a...0x1f58d, 0x1f590, 0x1f595...0x1f596, 0x1f5a4...0x1f5a5, 0x1f5a8 => true,
        0x1f5b1...0x1f5b2, 0x1f5bc, 0x1f5c2...0x1f5c4, 0x1f5d1...0x1f5d3, 0x1f5dc...0x1f5de => true,
        0x1f5e1, 0x1f5e3, 0x1f5e8, 0x1f5ef, 0x1f5f3, 0x1f5fa...0x1f64f, 0x1f680...0x1f6c5 => true,
        0x1f6cb...0x1f6d2, 0x1f6d5...0x1f6e5, 0x1f6e9, 0x1f6eb...0x1f6f0, 0x1f6f3...0x1f6ff => true,
        0x1f7da...0x1f7ff, 0x1f80c...0x1f80f, 0x1f848...0x1f84f, 0x1f85a...0x1f85f => true,
        0x1f888...0x1f88f, 0x1f8ae...0x1f8af, 0x1f8bc...0x1f8bf, 0x1f8c2...0x1f8cf => true,
        0x1f8d9...0x1f8ff, 0x1f90c...0x1f93a, 0x1f93c...0x1f945, 0x1f947...0x1f9ff => true,
        0x1fa58...0x1fa5f, 0x1fa6e...0x1faff, 0x1fc00...0x1fffd => true,
        else => false,
    };
}

// Decode only after checking the input cap. Compact safe scalar sequences in
// place without normalizing spelling, combining marks or variation selectors.
pub fn decode(encoded: []const u8, buffer: []u8) ![]const u8 {
    if (encoded.len > std.base64.standard.Encoder.calcSize(buffer.len)) return error.TooLong;
    const codec = if (std.mem.endsWith(u8, encoded, "=")) std.base64.standard else std.base64.standard_no_pad;
    const size = try codec.Decoder.calcSizeForSlice(encoded);
    if (size > buffer.len) return error.TooLong;
    try codec.Decoder.decode(buffer[0..size], encoded);
    var it = (try std.unicode.Utf8View.init(buffer[0..size])).iterator();
    var written: usize = 0;
    var start: usize = 0;
    var end: usize = 0;
    var after_pictograph = false;
    while (it.nextCodepointSlice()) |bytes| {
        const cp = std.unicode.utf8Decode(bytes) catch unreachable;
        if (cp < 32 or (cp >= 127 and cp <= 159)) return error.ControlCharacter;
        if (isFormat(cp)) {
            // Keep an emoji joiner only between pictographs. Ignore all other
            // format controls, including bidi overrides and isolated joiners.
            var lookahead = it;
            const next = lookahead.nextCodepoint();
            if (!(cp == 0x200d and after_pictograph and next != null and isPictograph(next.?))) continue;
        }
        after_pictograph = isPictograph(cp) or (after_pictograph and switch (cp) {
            0xfe0e, 0xfe0f, 0x1f3fb...0x1f3ff => true,
            else => false,
        });
        const space = switch (cp) {
            0x20, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => true,
            else => false,
        };
        const safe_bytes = if (cp == 0x2028 or cp == 0x2029) " " else bytes;
        std.mem.copyForwards(u8, buffer[written..][0..safe_bytes.len], safe_bytes);
        written += safe_bytes.len;
        if (!space) end = written else if (end == 0) start = written;
    }
    return buffer[start..@max(start, end)];
}

// Pressure may shorten a valid message. Keep a complete UTF-8 prefix and
// leave no dangling emoji joiner at the cut.
pub fn prefix(text: []const u8, limit: usize) []const u8 {
    if (text.len <= limit) return text;
    var n = limit;
    while (n > 0 and text[n] & 0xc0 == 0x80) n -= 1;
    const joiner = "\u{200d}";
    if (std.mem.endsWith(u8, text[0..n], joiner)) n -= joiner.len;
    return text[0..n];
}

test "byte caps preserve scalar boundaries and complete emoji joiners" {
    try std.testing.expectEqualStrings("ø", prefix("ø界", 4));
    try std.testing.expectEqualStrings("e", prefix("e\u{301}x", 2));
    try std.testing.expectEqualStrings("e\u{301}", prefix("e\u{301}x", 3));
    try std.testing.expectEqualStrings("👩🏽", prefix("👩🏽‍💻x", 12));
    try std.testing.expectEqualStrings("👩🏽‍💻", prefix("👩🏽‍💻x", 15));
}
