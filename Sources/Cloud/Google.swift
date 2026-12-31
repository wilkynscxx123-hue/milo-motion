import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// The one way to sign in. The password is typed on Google's own page, so Milo Motion never sees it.
enum Google {
    /// Names this app to Google. It is public and opens nothing by itself. Made in the Google Cloud console: OAuth client, type iOS.
    static let clientID = "135303095458-q0126lqfs6m00bccgbkoms7d0kd35lbl.apps.googleusercontent.com"
    /// Only the files Milo Motion makes. The rest of someone's Drive stays out of reach.
    static let drive = "https://www.googleapis.com/auth/drive.file"

    struct Account: Codable, Equatable { var id, email, name: String }
    /// Proof of who signed in, for the community server.
    struct Identity: Equatable, Sendable { var token: String; var nonce: String? }
    struct Claims: Decodable { var iss, aud, sub: String; var exp: Double; var email, name, nonce: String? }

    /// Read without checking the signature, which is fine only because the token comes straight from Google over a secure connection.
    static func claims(_ token: String) -> Claims? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var text = parts[1].replacing("-", with: "+").replacing("_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: String(text)).flatMap { try? JSONDecoder().decode(Claims.self, from: $0) }
    }
    static func hash(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
    static func random() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &b) == errSecSuccess else { return (0..<2).map { _ in UUID().uuidString }.joined() }
        return Data(b).urlSafe
    }

    /// What signing in needs from outside, so tests can stand in for Google.
    struct Door {
        var clientID: String
        var session: URLSession
        var keeps: Bool   // remembers the sign-in on this device
        var open: @MainActor (URL, String) async throws -> URL
        var ready: Bool { clientID.hasSuffix(".apps.googleusercontent.com") }
        @MainActor static var real: Door {
            let web = WebSignIn()
            return Door(clientID: Google.clientID, session: .unsaved, keeps: true) { try await web.open($0, scheme: $1) }
        }
    }
}

extension Data {
    var urlSafe: String { base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
}

@MainActor
private final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func open(_ url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { c in
            let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { reply, error in
                if let reply { c.resume(returning: reply) }
                else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { c.resume(throwing: DriveError.cancelled) }
                else { c.resume(throwing: error ?? DriveError.cancelled) }
            }
            s.presentationContextProvider = self
            session = s
            s.start()
        }
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }
}
