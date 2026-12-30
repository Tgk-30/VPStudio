import Testing

/// Thrown by a stub method a test does not supply. A new feature that calls
/// one more provider method fails the test that reached it, with the
/// method's name, instead of ending the whole run with fatalError.
enum UnusedStubCall: Error, CustomStringConvertible {
    case called(String)

    var description: String {
        switch self {
        case .called(let method): "A stub method this test does not supply was called: \(method)"
        }
    }

    static func record(_ method: String = #function, fileID: String = #fileID, line: Int = #line) -> UnusedStubCall {
        let call = UnusedStubCall.called("\(method) (\(fileID):\(line))")
        Issue.record(Comment(rawValue: call.description))
        return call
    }
}
