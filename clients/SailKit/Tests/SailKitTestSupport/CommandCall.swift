import Foundation

/// Command calls as harnesses gave them in chats on 5 December, words and line as they came: from
/// Codex a heredoc over many lines, a command of two lines and one line 2,000 characters long; from
/// Antigravity two `python3 -c` commands of many lines.
public struct CommandCall: Sendable {
    public let words: String
    public let line: String
    /// The words were cut for length, as the server cuts a call's words past 120 characters.
    public let clipped: Bool

    public init(words: String, line: String, clipped: Bool = false) {
        self.words = words
        self.line = line
        self.clipped = clipped
    }

    public static let heredoc = CommandCall(
        words: #"""
        python - <<'PY'
        from pathlib import Path
        p = Path('hello.txt')
        data = p.read_bytes()
        suffix = b'my name is chatgpt\n'
        assert data.endswith(suffix)
        p.write_bytes(data[:-len(suffix)] + b'\n' + suffix)
        PY
        tail -n 2 hello.txt
        """#,
        line: #"""
        /bin/bash -lc "python - <<'PY'
        from pathlib import Path
        p = Path('hello.txt')
        data = p.read_bytes()
        suffix = b'my name is chatgpt\\n'
        assert data.endswith(suffix)
        p.write_bytes(data[:-len(suffix)] + b'\\n' + suffix)
        PY
        tail -n 2 hello.txt"
        """#
    )

    /// The first of Codex's three rows the owner saw on 6 December, its shell's line escaping the
    /// words' backslash.
    public static let appended = CommandCall(words: #"printf '%s\n' 'my name is chatgpt' >> hello.txt && tail -n 1 hello.txt"#, line: #"/bin/bash -lc "printf '%s\\n' 'my name is chatgpt' >> hello.txt && tail -n 1 hello.txt""#)

    public static let twoLines = CommandCall(words: "set -C\n: > hello.txt && ls -l hello.txt", line: "/bin/bash -lc 'set -C\n: > hello.txt && ls -l hello.txt'")

    public static let long: CommandCall = {
        let words = String(String(repeating: #"printf '%s\n' 'my name is chatgpt' >> hello.txt && "#, count: 40).prefix(2000))
        return CommandCall(words: words, line: #"/bin/bash -lc ""# + words + #"""#)
    }()

    /// The path of the image a person uploaded to Antigravity, too long for a narrow row.
    public static let imagePath = "/home/dev/.gemini/antigravity-cli/brain/8ee0b63e-2da7-4603-b486-2d2fb21a54e0/.user_uploaded/uploaded_media_1796508774188.png"

    /// Antigravity's two of the same day: words of their own, and a `python3 -c` of many lines,
    /// the second as far as the screenshot shows it.
    public static let pixelColors = CommandCall(words: "Check image pixel colors", line: """
    python3 -c "
    from PIL import Image
    from collections import Counter
    img = Image.open('\(imagePath)').convert('RGBA')
    counts = Counter(img.getdata())
    for color, n in counts.most_common(5):
        print('#{:02X}{:02X}{:02X}'.format(*color[:3]), color, n)
    "
    """)

    public static let cornerPixel = CommandCall(words: "Read PNG corner pixel color", line: """
    python3 -c "
    import struct, zlib
    with open('\(imagePath)', 'rb') as f:
        data = f.read()
    pos = 8
    ihdr = None
    idat = bytearray()
    while pos < len(data):
        length = struct.unpack('>I', data[pos:pos+4])[0]
        ctype = data[pos+4:pos+8]
        cdata = data[pos+8:pos+8+length]
        if ctype == b'IHDR':
            ihdr = struct.unpack('>IIBBBBB', cdata)
        elif ctype == b'IDAT':
            idat.extend(cdata)
        elif ctype == b'IEND':
            break
        pos += 12 + length
    w, h, bd, ct = ihdr[:4]
    raw = zlib.decompress(bytes(idat))
    "
    """)

    public static let all = [heredoc, twoLines, long, pixelColors, cornerPixel]

    /// Codex's heredoc of 7 December as the server stored it, the person's name in it changed: its
    /// words the command's first 120 characters, cut for length, its shell's line whole.
    public static let clippedHeredoc = CommandCall(
        words: #"""
        python3 - <<'PY'
        from pathlib import Path
        p = Path('hi.md')
        with p.open('rb+') as f:
            data = f.read()
            if data and
        """#,
        line: #"""
        /bin/bash -lc "python3 - <<'PY'
        from pathlib import Path
        p = Path('hi.md')
        with p.open('rb+') as f:
            data = f.read()
            if data and not data.endswith(b'\\n'):
                f.write(b'\\n')
            f.write(b'hi, dock\\n')
        assert p.read_bytes().splitlines()[-1] == b'hi, dock'
        PY"
        """#,
        clipped: true
    )

    /// Codex's sed of 6 December, its shell's line closing its double quotes around each `$` to
    /// say it in single quotes.
    public static let requoted = CommandCall(
        words: #"sed -i '$s/Whats\|^\(.*\)my name is chatgpt$/\1\nmy name is chatgpt/' hello.txt && tail -2 hello.txt"#,
        line: #"/bin/bash -lc "sed -i '"'$s/Whats'"\\|"'^'"\\(.*\\)my name is chatgpt"'$/'"\\1\\nmy name is chatgpt/' hello.txt && tail -2 hello.txt""#
    )

    /// The call as a `tool` item's fields, numbered `id`.
    public func fields(id: String) -> [String: any Sendable] {
        ["id": id, "kind": "command", "words": words, "clipped": clipped, "detail": ["type": "command", "line": line, "background": false, "clipped": false] as [String: any Sendable]]
    }
}
