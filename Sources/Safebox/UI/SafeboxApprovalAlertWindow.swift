import AppKit
import SwiftUI

/// The app's floating Safebox approval alert: a borderless, non-activating
/// panel in the top-right corner of the screen under the pointer, above the
/// windows of every app and on every Space.
///
/// It can never become key, so it never takes keyboard focus from the app the
/// user is typing in; Allow and Deny answer to clicks only, and ignore them for
/// ``SafeboxApprovalBannerModel/decisionDelay`` after the requests change.
@MainActor
final class SafeboxApprovalAlertWindow: SafeboxApprovalAlertHosting {
    static let width: CGFloat = 440
    /// Distance from the screen's visible top and right edges.
    static let margin: CGFloat = 16

    private weak var appDelegate: AppDelegate?
    private let approvals: SafeboxApprovalRegistry
    private var panel: SafeboxApprovalAlertPanel?
    private var hostingView: SafeboxApprovalAlertHostingView?

    init(appDelegate: AppDelegate, approvals: SafeboxApprovalRegistry) {
        self.appDelegate = appDelegate
        self.approvals = approvals
    }

    /// In view: cmux is the active app, and the surface is in the selected
    /// workspace of its main window, which is the key or main window. A surface
    /// that cannot be located (a Dock panel, a closing window) counts as not in
    /// view, so the alert shows rather than staying silent.
    func isSurfaceInView(surfaceID: UUID, workspaceID: UUID) -> Bool {
        guard NSApp.isActive,
              let appDelegate,
              let located = appDelegate.locateSurface(surfaceId: surfaceID),
              located.tabManager.selectedTabId == located.workspaceId,
              let window = appDelegate.mainWindow(for: located.windowId),
              window.isVisible, !window.isMiniaturized,
              window.isKeyWindow || window.isMainWindow else {
            return false
        }
        return true
    }

    func location(of session: SafeboxSessionKey) -> String? {
        appDelegate?.safeboxSessionLabel(for: session)
    }

    func show(_ items: [SafeboxApprovalAlertItem]) {
        let rootView = SafeboxApprovalAlertView(approvals: approvals, items: items)
        let panel = self.panel ?? makePanel()
        let hostingView: SafeboxApprovalAlertHostingView
        if let existing = self.hostingView {
            existing.rootView = rootView
            hostingView = existing
        } else {
            hostingView = SafeboxApprovalAlertHostingView(rootView: rootView)
            panel.contentView = hostingView
            self.hostingView = hostingView
        }

        let size = NSSize(width: Self.width, height: ceil(hostingView.fittingSize.height))
        if panel.isVisible {
            // Keep the top-right corner where it is: the alert must not jump
            // under the pointer while the user is reaching for a button.
            let frame = panel.frame
            panel.setFrame(
                NSRect(x: frame.maxX - size.width, y: frame.maxY - size.height, width: size.width, height: size.height),
                display: true
            )
        } else {
            let visible = Self.screenUnderPointer()?.visibleFrame
                ?? NSRect(x: 0, y: 0, width: size.width + 2 * Self.margin, height: size.height + 2 * Self.margin)
            panel.setFrame(
                NSRect(
                    x: visible.maxX - size.width - Self.margin,
                    y: visible.maxY - size.height - Self.margin,
                    width: size.width,
                    height: size.height
                ),
                display: true
            )
            panel.orderFrontRegardless()
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func requestAttention() {
        guard !NSApp.isActive else { return }
        _ = NSApp.requestUserAttention(.informationalRequest)
    }

    private func makePanel() -> SafeboxApprovalAlertPanel {
        let panel = SafeboxApprovalAlertPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 80),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.setAccessibilityIdentifier("safebox-approval-alert")
        self.panel = panel
        return panel
    }

    private static func screenUnderPointer() -> NSScreen? {
        let pointer = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
    }
}

/// Never key or main: keyboard input stays in whatever app the user is typing in.
final class SafeboxApprovalAlertPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Takes the first click, so Allow and Deny work while another app is active.
final class SafeboxApprovalAlertHostingView: NSHostingView<SafeboxApprovalAlertView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The alert's content: per listed surface, where it is and the same banner
/// the terminal shows. Reads only the registry's pending requests.
struct SafeboxApprovalAlertView: View {
    let approvals: SafeboxApprovalRegistry
    let items: [SafeboxApprovalAlertItem]

    private static let cornerRadius: CGFloat = 10

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                let model = SafeboxApprovalBannerModel(approvals: approvals, surfaceID: item.surfaceID)
                if let presentation = model.presentation {
                    header(location: item.location)
                    SafeboxApprovalBanner(
                        presentation: presentation,
                        onAllow: { model.allow(presentation) },
                        onDeny: { model.deny(presentation) }
                    )
                    if item.id != items.last?.id {
                        Divider()
                    }
                }
            }
        }
        .frame(width: SafeboxApprovalAlertWindow.width)
        .background(Color(nsColor: SafeboxApprovalBanner.backgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.15))
        )
    }

    private func header(location: String?) -> some View {
        HStack(spacing: 6) {
            Text(String(localized: "safebox.alert.title", defaultValue: "cmux Safebox"))
                .font(.caption.weight(.semibold))
            if let location {
                // Verbatim: workspace and tab titles are never read as markdown.
                Text(verbatim: location)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }
}
