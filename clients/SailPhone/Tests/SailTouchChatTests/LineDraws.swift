import Testing

/// The suites that draw a conversation's lines, one test at a time: how often a line's body is evaluated is counted for the whole
/// process (``ChatCounters``), so a test that counts a redraw must not run while another draws lines of its own.
@Suite(.serialized)
enum LineDraws {}
