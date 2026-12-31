import Foundation
@testable import SailAPI
import SailKitTestSupport
import Testing

/// A field error's `remedy` (WIRE.md 4zzf): optional, omitted where the server has none, and read from the recorded refusals.
@Suite struct FieldRemedyWireTests {
    private static func refusal(_ body: String) throws -> Refusal {
        try JSONDecoder().decode(Refusal.self, from: Data(body.utf8))
    }

    private static func recorded(_ name: String, in folder: String) throws -> Refusal {
        let answer = try Wire.answer(name, in: folder, seq: 0)
        guard case let .refused(refusal) = SailJSON.refusal(answer, route: name) else { throw SailError.unsendable(name) }
        return refusal
    }

    @Test func aRecordedFieldErrorIsReadWithItsRemedy() throws {
        let slug = try Self.recorded("refusal-connector-slug-taken", in: "wire-next")
        #expect(slug.fieldErrors.map(\.remedy) == ["Try 'stripe-api-2'."])
        let hosts = try Self.recorded("refusal-connector-bad-hosts", in: "wire-next")
        #expect(hosts.fieldErrors.first?.remedy == "Use bare public hostnames or *.domain patterns (for example, 'api.github.com' or '*.example.com'), without https:// or paths.")
        let runner = try Self.recorded("refusal-runner-bad-max-computers", in: "wire-next")
        #expect(runner.fieldErrors.first?.remedy == "Enter a whole number between 1 and 1024 (default is 16).")
    }

    @Test func aRemedyLeftOutOrBlankIsNone() throws {
        let read = try Self.refusal(#"{"code":"invalid_request","message":"No.","field_errors":[{"field":"a","message":"A."},{"field":"b","message":"B.","remedy":" \n "},{"field":"c","message":"C.","remedy":""},{"field":"d","message":"D.","remedy":"Do d."}]}"#)
        #expect(read.fieldErrors.map(\.remedy) == [nil, nil, nil, "Do d."])
        #expect(FieldError(field: "a", message: "A.", remedy: " ").remedy == nil)
    }

    @Test func aProblemTakesTheRemedyOfTheFieldItIsSaidUnder() {
        let error = SailError.refused(Refusal(code: .known(.invalidRequest), message: "No.", fieldErrors: [
            FieldError(field: "a", message: "A."), FieldError(field: "b", message: "B.", remedy: "Do b."),
        ]))
        #expect(FieldProblem("No.", of: error).remedy == "Do b.")
        #expect(FieldProblem("No.", of: error) { $0 == "a" }.remedy == nil)
        #expect(FieldProblem("No.", of: .unreachable("down")).remedy == nil)
        #expect(FieldProblem(FieldError(field: "b", message: "B.", remedy: "Do b.")).lines == ["B.", "Do b."])
    }

    @Test func severalSaidAsOneKeepEachRemedyOnce() {
        let joined = FieldProblem.joined([FieldProblem("A.", remedy: "Do it."), FieldProblem("B."), FieldProblem("C.", remedy: "Do it.")])
        #expect(joined == FieldProblem("A. B. C.", remedy: "Do it.") && FieldProblem.joined([]) == nil)
        #expect(FieldProblem.joined([FieldProblem("A.")])?.lines == ["A."])
    }
}
