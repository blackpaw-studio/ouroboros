// SPDX-License-Identifier: Apache-2.0
#if os(iOS)
import SwiftUI
import UIKit

/// The floating button and the editor sheet, in a window of their own above the app's.
///
/// In the app's own window the button would sit under any sheet the app keeps up (a bottom sheet
/// that never goes away, say), and the editor could not present over it. A window one level up has neither problem. It passes every
/// touch outside the button, and the editor once it is open, through to the app.
@MainActor
final class OuroborosOverlay {
    private var window: PassThroughWindow?
    private var appKeyWindow: UIWindow?

    /// Shows the overlay in `scene`, once. A nil scene (the wrapped view left the screen) takes it down.
    func attach(to scene: UIWindowScene?, session: OuroborosSession) {
        guard let scene else { return detach() }
        if let window, window.windowScene === scene { return }
        detach()
        let appWindow = scene.windows.first { !($0 is PassThroughWindow) }
        let window = PassThroughWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        if let tint = appWindow?.tintColor { window.tintColor = tint }
        let root = UIHostingController(rootView: OuroborosOverlayRoot(
            session: session,
            onEditingChange: { [weak self] isEditing in self?.setEditing(isEditing) },
            onButtonFrameChange: { [weak window] frame in window?.buttonFrame = frame }
        ))
        root.view.backgroundColor = .clear
        window.rootViewController = root
        window.isHidden = false   // not makeKey(): the app's window stays key until the editor opens
        self.window = window
    }

    func detach() {
        window?.isHidden = true
        window = nil
        appKeyWindow = nil
    }

    /// The editor's text field needs a key window; the app gets the role back when the editor closes.
    private func setEditing(_ isEditing: Bool) {
        guard let window else { return }
        if isEditing {
            appKeyWindow = window.windowScene?.keyWindow.flatMap { $0 === window ? nil : $0 }
            window.makeKey()
        } else if window.isKeyWindow {
            appKeyWindow?.makeKey()
            appKeyWindow = nil
        }
    }
}

/// Takes touches only where the overlay has something: the button, or the editor's own views.
///
/// SwiftUI's hosting view answers a hit test for its whole bounds, button or not, so which points belong to the button
/// is reported by the view itself (`buttonFrame`) and everything else falls through to the app's window. While the
/// editor is presented its views take every touch.
private final class PassThroughWindow: UIWindow {
    var buttonFrame: CGRect = .zero

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard rootViewController?.presentedViewController != nil || buttonFrame.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

private struct OuroborosOverlayRoot: View {
    let session: OuroborosSession
    let onEditingChange: (Bool) -> Void
    let onButtonFrameChange: (CGRect) -> Void

    var body: some View {
        @Bindable var session = session
        Color.clear
            .overlay(alignment: .bottomTrailing) {
                EditButton(isBuilding: session.isBuilding) { session.isSheetPresented = true }
                    .background(GeometryReader { proxy in
                        let frame = proxy.frame(in: .global)
                        Color.clear
                            .onAppear { onButtonFrameChange(frame) }
                            .onChange(of: frame) { _, frame in onButtonFrameChange(frame) }
                    })
                    .padding(.trailing, 20)
                    .padding(.bottom, 12)
            }
            .sheet(isPresented: $session.isSheetPresented) {
                EditorSheet()
                    .environment(session)
            }
            .onChange(of: session.isSheetPresented) { _, isPresented in onEditingChange(isPresented) }
    }
}

/// Reports the window scene its view is in, and nil when it leaves the screen.
struct SceneReader: UIViewRepresentable {
    let onChange: @MainActor (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> UIView { Probe(onChange: onChange) }
    func updateUIView(_ view: UIView, context: Context) {}

    private final class Probe: UIView {
        let onChange: @MainActor (UIWindowScene?) -> Void
        init(onChange: @escaping @MainActor (UIWindowScene?) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let scene = window?.windowScene
            Task { @MainActor in onChange(scene) }
        }
    }
}
#endif
