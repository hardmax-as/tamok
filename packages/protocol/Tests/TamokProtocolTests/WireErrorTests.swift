import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WireErrorTests {
  @Test(arguments: [true, false]) func refusalMetadataSurvivesRoundTrip(noInput: Bool) throws {
    let data = try JSONSerialization.data(withJSONObject: [
      "code": "refused", "message": "Refused", "previewRefusal": "sensitive", "noSessionInput": noInput,
    ])
    let error = try JSONDecoder().decode(WireError.self, from: data)
    #expect(error.previewRefusal == .sensitive)
    let encoded = try WireCoding.wireEncoder().encode(error)
    let fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(fields["previewRefusal"] as? String == "sensitive")
    #expect(fields["noSessionInput"] as? Bool == noInput)
  }

  @Test func legacyErrorsKeepRefusalMetadataAbsent() throws {
    let data = Data(#"{"code":"refused","message":"Refused"}"#.utf8)
    let error = try JSONDecoder().decode(WireError.self, from: data)
    #expect(error == WireError(code: .refused, message: "Refused"))
    let encoded = try WireCoding.wireEncoder().encode(error)
    let fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(fields["previewRefusal"] == nil)
    #expect(fields["noSessionInput"] == nil)
  }
}
