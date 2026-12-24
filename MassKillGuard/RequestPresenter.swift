import AppKit
import MassKillGuardApp

/// Does what the user asks for in a menu or anywhere else, and says so when it does
/// not work. The extension asks for the password by itself.
final class RequestPresenter {
    private let guardModel: GuardModel

    init(guardModel: GuardModel) {
        self.guardModel = guardModel
    }

    /// Lets the next mass kill go ahead, within a minute.
    func allowNextKill() {
        perform(.allowNextKill)
    }

    func pause(for length: GuardRequest.PauseLength) {
        perform(.pause(length))
    }

    /// Ends a pause, which needs no password.
    func resume() {
        Task {
            do throws(GuardServiceError) {
                try await guardModel.resumeGuard()
            } catch {
                await Self.show(RequestFailure(of: nil, error))
            }
        }
    }

    private func perform(_ request: GuardRequest) {
        Task {
            do throws(GuardServiceError) {
                try await guardModel.perform(request)
            } catch {
                await Self.show(RequestFailure(of: request, error))
            }
        }
    }

    /// Says what has not happened. Returns when the user has read it.
    ///
    /// - Parameter window: The window that it belongs to, if there is one.
    static func show(_ failure: RequestFailure, for window: NSWindow? = nil) async {
        await show(title: failure.title, explanation: failure.explanation, for: window)
    }

    static func show(title: String, explanation: String, for window: NSWindow? = nil) async {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = explanation
        alert.addAction(NSAlertAction(title: "OK", style: .default, handler: nil))
        // An app without a place in the Dock is hardly ever in front by itself.
        NSApp.activate()
        // On a window that is closed nobody would see it.
        await alert.present(for: window?.isVisible == true ? window : nil)
    }
}
