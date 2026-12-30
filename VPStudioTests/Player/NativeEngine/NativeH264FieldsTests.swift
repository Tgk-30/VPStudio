import Foundation
import Testing
@testable import VPStudio

@Suite("H.264 sequences that allow fields")
struct NativeH264FieldsTests {
    /// The configuration records of x264 films, cut after the first sequence parameter set, and two written by hand.
    static let records: [(String, Bool)] = [
        ("014d001effe10016674d001e9656108a1000000300100000030328f162ee", true), // both fields in one packet
        ("0164001effe100186764001eacd940b424d8088000000300800000190f8a14cb", true), // fields woven per block
        ("0164001effe100196764001eacd940b4126c0440000003004000000c83c58b6580", false), // frames
        ("01f4001effe1001b67f4001e919b281405ff1380880000030008000003019078b16cb0", false), // frames in 4:4:4
        ("0164001effe100936764001ead84070e1c08470e0423870211c3870211c85070e0423870e0423870211c38108e1d0b0e1c08470e1c08470e0423870211c390d0e1c08470e0423870e0423870211c3a1c1c38108e1c08470e0423870e0423870211c38108e1c38108e1c08470e0423870211c3870211c38108e1c08470e1c08470e0423870211c38108e1c38108e1c084742352a66004b2502d0932", true), // written by hand: quantiser lists and the second kind of picture order, fields
        ("0164001effe100936764001ead84070e1c08470e0423870211c3870211c85070e0423870e0423870211c38108e1d0b0e1c08470e1c08470e0423870211c390d0e1c08470e0423870e0423870211c3a1c1c38108e1c08470e0423870e0423870211c38108e1c38108e1c08470e0423870211c3870211c38108e1c08470e1c08470e0423870211c38108e1c38108e1c084742352a66004b2502d0499", false), // written by hand: quantiser lists and the second kind of picture order, frames
    ]

    @Test func onlyASequenceOfWholeFramesAllowsNoFields() {
        for (hex, fields) in Self.records {
            let digits = Array(hex)
            let record = Data(stride(from: 0, to: digits.count, by: 2).map { UInt8(String(digits[$0...($0 + 1)]), radix: 16)! })
            #expect(NativeEngineVideoFormat.h264AllowsFields(configuration: record) == fields, "\(hex)")
            // Cut short it says nothing, and the film keeps its usual way.
            for length in 0..<record.count where length < 14 {
                #expect(!NativeEngineVideoFormat.h264AllowsFields(configuration: record.prefix(length)))
            }
        }
    }
}
