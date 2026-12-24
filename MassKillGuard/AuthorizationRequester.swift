import Foundation
import MassKillGuardApp
import Security

/// Makes what the extension needs to ask for a password on behalf of this app.
///
/// Nobody is asked for anything here, and no right is obtained: the extension turns
/// down an authorization that has the right already.
enum AuthorizationRequester {
    private final class Authorization: RequestAuthorization {
        let externalForm: Data
        private let reference: AuthorizationRef

        init(reference: AuthorizationRef, externalForm: Data) {
            self.reference = reference
            self.externalForm = externalForm
        }

        isolated deinit {
            // From now on nobody can use the external form any more. Destroying
            // rights would also lock what the user has unlocked in other apps.
            AuthorizationFree(reference, [])
        }
    }

    /// Makes an authorization for one request.
    static func makeAuthorization() throws(GuardServiceError) -> any RequestAuthorization {
        var reference: AuthorizationRef?
        var status = AuthorizationCreate(nil, nil, [], &reference)
        guard status == errAuthorizationSuccess, let reference else {
            throw GuardServiceError(.failed, "The system does not let this app ask for a password (\(status)).")
        }
        var form = AuthorizationExternalForm()
        status = AuthorizationMakeExternalForm(reference, &form)
        guard status == errAuthorizationSuccess else {
            AuthorizationFree(reference, [])
            throw GuardServiceError(.failed, "The system does not let this app ask for a password (\(status)).")
        }
        return Authorization(reference: reference, externalForm: withUnsafeBytes(of: form) { Data($0) })
    }
}
