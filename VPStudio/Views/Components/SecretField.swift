import SwiftUI

/// A hidden field for what is no password of the wearer's: a provider's key, or the password of an account made for somebody
/// else. After a plain hidden field the system asks "Save Password?" over the next pages, and Save would put that value among
/// the wearer's own passwords (U82). A field for a code is not offered. Sign-in fields stay plain on purpose.
struct SecretField: View {
    @Binding var text: String

    var body: some View {
        SecureField("", text: $text)
            #if !os(macOS)
            .textContentType(.oneTimeCode)
            #endif
    }
}
