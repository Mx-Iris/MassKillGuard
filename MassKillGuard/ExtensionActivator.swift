import Foundation
import FoundationToolbox
import MassKillGuardAppCore
import MassKillGuardInterface
import Observation
import os
import SystemExtensions

/// Installs, replaces and removes the system extension. Only an app can ask the
/// system for that, and only for an extension it contains.
@Observable
@Loggable(subsystem: "local.mass-kill-guard")
final class ExtensionActivator: NSObject {
    /// What a request is for.
    private enum Purpose {
        case look
        case activate
        case remove
    }

    /// How long the system has to tell which extensions there are.
    private static let lookTime = Duration.seconds(5)

    /// How far the extension has come.
    private(set) var activation: ExtensionActivation

    /// The requests the system has not finished yet.
    @ObservationIgnored private var pending: [OSSystemExtensionRequest: Purpose] = [:]
    @ObservationIgnored private var removalContinuations: [CheckedContinuation<ExtensionActivation.Removal, Never>] = []

    override init() {
        let folder = Bundle.main.bundleURL.appending(path: "Contents/Library/SystemExtensions/\(GuardService.name).systemextension")
        let version = Bundle(url: folder)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        activation = ExtensionActivation(bundledVersion: version.flatMap(ExtensionVersion.init))
        super.init()
    }

    /// Has the extension of this app activated, unless the system has it or a
    /// newer one already.
    func activateIfNeeded() {
        guard let version = activation.bundledVersion else {
            #log(.default, "this app has no extension to activate")
            return
        }
        #log(.default, "this app has extension \(version, privacy: .public)")
        let request = OSSystemExtensionRequest.propertiesRequest(forExtensionWithIdentifier: GuardService.name, queue: .main)
        submit(request, for: .look)
        Task {
            try? await Task.sleep(for: Self.lookTime)
            if finish(request) != nil {
                activateWithoutKnowing("no answer within \(Self.lookTime)")
            }
        }
    }

    /// Has the extension removed, whatever its version. The system asks for the
    /// password of an administrator.
    func remove() async -> ExtensionActivation.Removal {
        guard activation.bundledVersion != nil else {
            let removal = activation.removalHasFailed(.notFound)
            #log(.error, "removing the extension: \(String(describing: removal), privacy: .public)")
            return removal
        }
        return await withCheckedContinuation { continuation in
            removalContinuations.append(continuation)
            if removalContinuations.count == 1 {
                submit(.deactivationRequest(forExtensionWithIdentifier: GuardService.name, queue: .main), for: .remove)
            }
        }
    }

    // MARK: - Requests

    private func submit(_ request: OSSystemExtensionRequest, for purpose: Purpose) {
        #log(.default, "asking the system to \(String(describing: purpose), privacy: .public)")
        pending[request] = purpose
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    /// - Returns: What the request was for, or `nil` when nobody waits for it any
    ///   more.
    private func finish(_ request: OSSystemExtensionRequest) -> Purpose? {
        pending.removeValue(forKey: request)
    }

    private func activate() {
        submit(.activationRequest(forExtensionWithIdentifier: GuardService.name, queue: .main), for: .activate)
    }

    private func activateWithoutKnowing(_ reason: String) {
        #log(.error, "cannot tell which extensions there are: \(reason, privacy: .public)")
        activation.activatesWithoutKnowing()
        activate()
    }

    private func finishRemoval(_ removal: ExtensionActivation.Removal) {
        #log(.default, "removing the extension: \(String(describing: removal), privacy: .public)")
        let continuations = removalContinuations
        removalContinuations = []
        continuations.forEach { $0.resume(returning: removal) }
    }

    private func logState() {
        #log(.default, "extension: \(String(describing: self.activation.state), privacy: .public)")
    }
}

// Every request names the main queue, so all of this is called there.
extension ExtensionActivator: OSSystemExtensionRequestDelegate {
    func request(_ request: OSSystemExtensionRequest, foundProperties properties: [OSSystemExtensionProperties]) {
        guard finish(request) != nil else {
            return
        }
        let copies = properties.map { copy in
            ExtensionActivation.InstalledCopy(
                version: ExtensionVersion(copy.bundleVersion), isEnabled: copy.isEnabled, isUninstalling: copy.isUninstalling
            )
        }
        #log(.default, "the system has \(String(describing: copies), privacy: .public)")
        let needsActivation = activation.needsActivation(given: copies)
        logState()
        if needsActivation {
            activate()
        }
    }

    func request(
        _ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
        withExtension replacement: OSSystemExtensionProperties
    ) -> OSSystemExtensionRequest.ReplacementAction {
        let isReplaced = activation.replaces(
            ExtensionVersion(existing.bundleVersion), with: ExtensionVersion(replacement.bundleVersion)
        )
        #log(.default, """
        \(isReplaced ? "replacing" : "keeping", privacy: .public) \(existing.bundleVersion, privacy: .public), \
        the app has \(replacement.bundleVersion, privacy: .public)
        """)
        return isReplaced ? .replace : .cancel
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        // Removing needs a password instead, and that is asked for by itself.
        if pending[request] == .activate {
            activation.needsApproval()
            logState()
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        let needsRestart = result == .willCompleteAfterReboot
        switch pending[request] {
        case .activate:
            _ = finish(request)
            activation.activationHasFinished(needsRestart: needsRestart)
            logState()
        case .remove:
            _ = finish(request)
            finishRemoval(activation.removalHasFinished(needsRestart: needsRestart))
        // What was found comes separately.
        case .look, nil:
            break
        }
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: any Error) {
        let purpose = finish(request)
        let failure = Self.failure(error)
        #log(.error, """
        the system could not \(purpose.map { String(describing: $0) } ?? "do something", privacy: .public): \
        \(error as NSError, privacy: .public)
        """)
        switch purpose {
        case .look:
            activateWithoutKnowing(error.localizedDescription)
        case .activate:
            activation.activationHasFailed(failure)
            logState()
        case .remove:
            finishRemoval(activation.removalHasFailed(failure))
        case nil:
            break
        }
    }

    private static func failure(_ error: any Error) -> ExtensionActivation.Failure {
        switch (error as? OSSystemExtensionError)?.code {
        case .extensionNotFound: .notFound
        case .requestCanceled: .cancelled
        default: .other(reason: error.localizedDescription)
        }
    }
}
