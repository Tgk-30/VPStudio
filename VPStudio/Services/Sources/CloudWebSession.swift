import AuthenticationServices
import UIKit

/// Match only the callback of the foreground authentication session. Don't
/// register an app-wide URL handler for an identifier supplied at runtime.
@MainActor
private final class CloudWebSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let anchor: UIWindow
    private var session: ASWebAuthenticationSession?
    private var completion: CheckedContinuation<URL, Error>?

    init(anchor: UIWindow) { self.anchor = anchor }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }

    func signIn(url: URL, scheme: String) async throws -> URL {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                let flow = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { [weak self] url, error in
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    let success = error == nil ? url : nil
                    Task { @MainActor in
                        if cancelled { self?.finish(.failure(CancellationError())) }
                        else if let success { self?.finish(.success(success)) }
                        else { self?.finish(.failure(SourceIssue.authentication)) }
                    }
                }
                session = flow
                flow.presentationContextProvider = self
                flow.prefersEphemeralWebBrowserSession = true
                if !flow.start() { finish(.failure(SourceIssue.authentication)) }
            }
        } onCancel: {
            Task { @MainActor in
                self.session?.cancel()
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        session = nil
        let callback = completion
        completion = nil
        callback?.resume(with: result)
    }
}

extension CloudAuthorization {
    @MainActor
    static func present(_ url: URL, _ scheme: String) async throws -> URL {
        let windows = UIApplication.shared.connectedScenes.compactMap { scene -> UIWindow? in
            guard scene.activationState == .foregroundActive else { return nil }
            return (scene as? UIWindowScene)?.keyWindow
        }
        guard let anchor = windows.first else { throw SourceIssue.authentication }
        return try await CloudWebSession(anchor: anchor).signIn(url: url, scheme: scheme)
    }
}
