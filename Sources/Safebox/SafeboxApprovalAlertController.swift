import AppKit
import Foundation
import Observation

/// One terminal surface listed in the floating approval alert.
struct SafeboxApprovalAlertItem: Equatable, Identifiable {
    let surfaceID: UUID
    /// "Workspace › Tab" of the surface, nil when it cannot be resolved.
    let location: String?
    var id: UUID { surfaceID }
}

/// What the alert controller needs from the app: where a surface is, and the
/// floating window itself. Tests use a fake.
@MainActor
protocol SafeboxApprovalAlertHosting: AnyObject {
    /// Whether the user can see the surface's in-window banner right now.
    func isSurfaceInView(surfaceID: UUID, workspaceID: UUID) -> Bool
    func location(of session: SafeboxSessionKey) -> String?
    /// Shows the floating alert with `items`, or updates the one on screen.
    func show(_ items: [SafeboxApprovalAlertItem])
    func hide()
    /// Bounces the Dock icon once without activating the app.
    func requestAttention()
}

/// Shows a floating alert above every app's windows while a Safebox request
/// waits for a surface whose in-window banner the user cannot see: cmux is not
/// the active app, or the surface is not in the selected workspace of the key
/// window. The in-window banner stays; the alert hides as soon as the request
/// is answered, times out, or its surface comes into view.
///
/// It never activates the app or takes keyboard focus, so typing in another
/// app can never answer a request.
@MainActor
final class SafeboxApprovalAlertController {
    /// How often visibility is rechecked while a request is pending; switching
    /// tabs or windows inside cmux has no single notification to follow.
    static let recheckInterval: TimeInterval = 1

    private let registry: SafeboxApprovalRegistry
    private let host: SafeboxApprovalAlertHosting

    private var shownItems: [SafeboxApprovalAlertItem] = []
    /// Requests the Dock icon already bounced for; a request bounces once even
    /// when its surface goes in and out of view.
    private var attentionRequestIDs: Set<UUID> = []
    private var recheckTimer: Timer?
    private var appObservers: [NSObjectProtocol] = []
    private var isStarted = false

    init(registry: SafeboxApprovalRegistry, host: SafeboxApprovalAlertHosting) {
        self.registry = registry
        self.host = host
    }

    /// Follows the registry's pending requests and app activation from now on.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
            appObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.recheck() }
            })
        }
        observe()
    }

    func sync(_ pendingRequests: [SafeboxApprovalRequest]) {
        var items: [SafeboxApprovalAlertItem] = []
        var listedSurfaces: Set<UUID> = []
        var inViewSurfaces: Set<UUID> = []
        for request in pendingRequests {
            let surfaceID = request.session.surfaceID
            guard !listedSurfaces.contains(surfaceID), !inViewSurfaces.contains(surfaceID) else { continue }
            if host.isSurfaceInView(surfaceID: surfaceID, workspaceID: request.workspaceID) {
                inViewSurfaces.insert(surfaceID)
                continue
            }
            listedSurfaces.insert(surfaceID)
            items.append(SafeboxApprovalAlertItem(surfaceID: surfaceID, location: host.location(of: request.session)))
        }

        let alertedRequestIDs = Set(
            pendingRequests.filter { listedSurfaces.contains($0.session.surfaceID) }.map(\.id)
        )
        if !alertedRequestIDs.isSubset(of: attentionRequestIDs) {
            host.requestAttention()
        }
        let pendingIDs = Set(pendingRequests.map(\.id))
        attentionRequestIDs = attentionRequestIDs.intersection(pendingIDs).union(alertedRequestIDs)

        if items.isEmpty {
            if !shownItems.isEmpty { host.hide() }
        } else {
            // Also when the items are unchanged: a request joining a listed
            // surface adds a line, and the window refits to it.
            host.show(items)
        }
        shownItems = items
        updateRecheckTimer(hasPending: !pendingRequests.isEmpty)
    }

    private func recheck() {
        sync(registry.pendingRequests)
    }

    private func updateRecheckTimer(hasPending: Bool) {
        if hasPending, recheckTimer == nil {
            recheckTimer = Timer.scheduledTimer(withTimeInterval: Self.recheckInterval, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.recheck() }
            }
        } else if !hasPending {
            recheckTimer?.invalidate()
            recheckTimer = nil
        }
    }

    private func observe() {
        // Only the read of `pendingRequests` is tracked; the window updates in
        // `sync` run outside the tracking scope.
        let pending = withObservationTracking {
            registry.pendingRequests
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observe()
            }
        }
        sync(pending)
    }
}
