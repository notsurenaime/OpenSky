// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import OpenSkyCore
import SwiftUI

/// The one visible element: a small glass lens that opens into a capsule when there is something to say.
struct CapsuleView: View {
    @Bindable var session: Session
    var growUp = false
    /// Draws a plain surface instead of glass, for pictures made without the window server.
    var flat = false
    var onSize: (CGSize) -> Void = { _ in }
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var calm
    private let spring = Animation.spring(response: 0.34, dampingFraction: 0.82)

    private var expanded: Bool { session.phase != .idle || session.timerRinging != nil }
    private var line: String {
        switch session.phase {
        case .listening: session.heard.isEmpty ? L("Ich höre", "Listening") : session.heard
        case .thinking: session.heard
        case .idle: session.timerText
        default: session.text
        }
    }
    private var quiet: Bool { session.phase == .thinking || (session.phase == .listening && session.heard.isEmpty) }
    private var long: Bool { [.answer, .confirm, .error].contains(session.phase) && (session.text.count > 44 || !session.sources.isEmpty || session.phase == .confirm) }

    var body: some View {
        HStack(alignment: long ? .top : .center, spacing: 0) {
            Mark(mood: session.mood, level: session.level)
                .frame(width: 48, height: 48).padding(.vertical, long ? 2 : 0).padding(.leading, expanded ? 3 : 0)
            if expanded { content.padding(.trailing, 18).padding(.leading, 5).transition(calm ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .leading))) }
        }
        .frame(minHeight: 48)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(.rect(cornerRadius: 24))
        .modifier(Surface(radius: 24, flat: flat, on: expanded))
        .onHover { session.hovering = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel("OpenSky")
        .animation(calm ? .easeOut(duration: 0.12) : spring, value: session.phase)
        .animation(calm ? nil : spring, value: line.count / 6)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { onSize($0) }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: growUp ? .bottom : .top)
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .typing:
            TextField(L("Was soll ich tun?", "What should I do?"), text: $session.draft)
                .textFieldStyle(.plain).font(.system(size: 14, weight: .medium)).frame(width: 300)
                .focused($typing).onAppear { typing = true }
                .onSubmit { session.submitDraft() }.onExitCommand { session.cancel() }
        case .confirm:
            let parts = session.text.split(separator: "\n", maxSplits: 1).map(String.init)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(parts.first ?? "").font(.system(size: 14, weight: .semibold))
                    if parts.count > 1 { ScrollView { Text(parts[1]).font(.system(size: 13)).foregroundStyle(.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 190).fixedSize(horizontal: false, vertical: true) }
                }.padding(.top, 11)
                HStack(spacing: 8) {
                    Button(L("Ja, ausführen", "Yes, go ahead")) { session.answerConsent(true) }.buttonStyle(Pill(strong: true))
                    Button(L("Abbrechen", "Cancel")) { session.answerConsent(false) }.buttonStyle(Pill(strong: false))
                }.padding(.bottom, 12)
            }.frame(maxWidth: 340, alignment: .leading)
        case .answer where long:
            VStack(alignment: .leading, spacing: 9) {
                ScrollView { Text(rich).font(.system(size: 14)).lineSpacing(2.5).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden).frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
                if !session.sources.isEmpty { SourceRow(sources: session.sources) }
            }.padding(.vertical, 12).frame(width: 350)
        default:
            Text(line).font(.system(size: 14, weight: .medium)).foregroundStyle(quiet ? .secondary : .primary)
                .lineLimit(session.phase == .error ? 4 : 2).truncationMode(.head).multilineTextAlignment(.leading)
                .contentTransition(.opacity).frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: line.count < 44, vertical: true)
                .padding(.vertical, 10)
        }
    }
    private var rich: AttributedString { (try? AttributedString(markdown: session.text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(session.text) }
}

private struct Surface: ViewModifier {
    var radius: CGFloat, flat: Bool, on: Bool
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        if flat && !on { content } else if flat { content.background(scheme == .dark ? Color(white: 0.16, opacity: 0.86) : Color(white: 1, opacity: 0.72), in: .rect(cornerRadius: radius)).overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(scheme == .dark ? 0.12 : 0.6))) }
        else { content.glassEffect(on ? .regular : .identity, in: .rect(cornerRadius: radius)) }
    }
}

/// The panel never becomes the key window, so system buttons would look disabled in it.
private struct Pill: ButtonStyle {
    var strong: Bool
    @State private var hover = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13, weight: .medium)).foregroundStyle(strong ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(strong ? AnyShapeStyle(Color(nsColor: Palette.low)) : AnyShapeStyle(.quaternary), in: .capsule)
            .brightness(c.isPressed ? -0.08 : hover ? 0.05 : 0).scaleEffect(c.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: c.isPressed).onHover { hover = $0 }
    }
}

private struct SourceRow: View {
    var sources: [Source]
    var body: some View {
        HStack(spacing: 6) {
            ForEach(sources.prefix(3), id: \.url) { s in
                if let u = URL(string: s.url), let h = u.host() {
                    Button { NSWorkspace.shared.open(u) } label: { Text(h.replacingOccurrences(of: "www.", with: "")).lineLimit(1).font(.system(size: 11, weight: .medium)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 3).background(.quaternary.opacity(0.6), in: .capsule).help(s.title)
                }
            }
        }
    }
}

/// Holds the capsule above all windows without ever taking focus, except while typing.
@MainActor final class CapsulePanel: NSPanel {
    private let session: Session
    private let host: Host
    private var shrink: DispatchWorkItem?, size = CGSize(width: 48, height: 48), grip: (NSPoint, NSPoint)?
    var onMenu: (NSEvent, NSView) -> Void = { _, _ in }
    private let margin: CGFloat = 12
    /// Horizontal centre and top edge as fractions of the visible screen.
    private var spot: CGPoint {
        get { (UserDefaults.standard.array(forKey: "spot") as? [Double]).flatMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil } ?? CGPoint(x: 0.5, y: 1) }
        set { UserDefaults.standard.set([newValue.x, newValue.y], forKey: "spot") }
    }
    private var growUp: Bool { spot.y < 0.45 }

    final class Host: NSHostingView<CapsuleView> {
        var down: (NSEvent) -> Bool = { _ in false }, drag: (NSEvent) -> Void = { _ in }, up: (NSEvent) -> Void = { _ in }, menuClick: (NSEvent) -> Void = { _ in }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) { if !down(e) { super.mouseDown(with: e) } }
        override func mouseDragged(with e: NSEvent) { drag(e) }
        override func mouseUp(with e: NSEvent) { up(e); super.mouseUp(with: e) }
        override func rightMouseDown(with e: NSEvent) { menuClick(e) }
    }

    init(_ session: Session) {
        self.session = session
        host = Host(rootView: CapsuleView(session: session))
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        title = "OpenSky"; isOpaque = false; backgroundColor = .clear; hasShadow = false; level = .statusBar; hidesOnDeactivate = false; animationBehavior = .none; isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        host.sizingOptions = []; contentView = host
        refreshRoot()
        host.down = { [weak self] e in guard let self else { return false }; self.grip = (NSEvent.mouseLocation, self.frame.origin); return self.session.phase == .idle || self.session.timerRinging != nil }
        host.drag = { [weak self] _ in self?.dragged() }
        host.up = { [weak self] _ in self?.released() }
        host.menuClick = { [weak self] e in guard let self else { return }; self.onMenu(e, self.host) }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.place() } }
        follow()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var canBecomeKey: Bool { session.phase == .typing }
    override var canBecomeMain: Bool { false }
    private func refreshRoot() { host.rootView = CapsuleView(session: session, growUp: growUp, onSize: { [weak self] s in self?.fit(s) }) }

    /// Reacts to every phase change.
    private func follow() {
        withObservationTracking { _ = session.phase; _ = session.timerRinging } onChange: { [weak self] in Task { @MainActor in self?.changed(); self?.follow() } }
    }
    private func changed() {
        if session.phase == .typing { place(); makeKeyAndOrderFront(nil) }
        else if isKeyWindow { orderOut(nil) }
        refresh()
    }
    func refresh() {
        let visible = session.phase != .idle || session.timerRinging != nil || Settings.current.showWhenIdle
        if visible { if !isVisible { place(); orderFrontRegardless() } }
        else if isVisible { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in guard let self, self.session.phase == .idle, !Settings.current.showWhenIdle else { return }; self.orderOut(nil) } }
    }
    /// The window grows at once and shrinks after the animation, so nothing is ever cut off.
    private func fit(_ s: CGSize) {
        shrink?.cancel()
        let old = size; size = s
        if s.width >= old.width || s.height >= old.height { place(CGSize(width: max(s.width, old.width), height: max(s.height, old.height))) }
        let w = DispatchWorkItem { [weak self] in self?.place() }
        shrink = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }
    private func place(_ want: CGSize? = nil) {
        guard grip == nil || want == nil, let screen = (isVisible ? self.screen : nil) ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let s = want ?? size, v = screen.visibleFrame, full = screen.frame, top = full.maxY - max(screen.safeAreaInsets.top, full.maxY - v.maxY) + 6
        // Extra room lets the spring overshoot.
        let w = s.width + margin * 2 + 24, h = s.height + margin * 2 + 12
        let cx = min(max(full.minX + full.width * spot.x, full.minX + s.width / 2 + 8), full.maxX - s.width / 2 - 8)
        let edge = growUp ? max(v.minY, v.minY + (top - v.minY) * spot.y - 48 - margin) : v.minY + (top - v.minY) * spot.y
        let r = NSRect(x: (cx - w / 2).rounded(), y: (growUp ? edge : edge - h).rounded(), width: w.rounded(), height: h.rounded())
        if r != frame { setFrame(r, display: true) }
    }
    private func dragged() {
        guard let (m, o) = grip else { return }
        let n = NSEvent.mouseLocation, dx = n.x - m.x, dy = n.y - m.y
        guard abs(dx) + abs(dy) > 4 || moved else { return }
        moved = true; setFrameOrigin(NSPoint(x: o.x + dx, y: o.y + dy))
    }
    private var moved = false
    private func released() {
        defer { grip = nil; moved = false }
        guard moved else { if session.phase == .idle || session.timerRinging != nil { session.toggle() }; return }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? self.screen else { return }
        let v = screen.visibleFrame, full = screen.frame, top = full.maxY - max(screen.safeAreaInsets.top, full.maxY - v.maxY) + 6
        var x = (frame.midX - full.minX) / full.width, y = ((growUp ? frame.minY + margin + 48 + margin : frame.maxY) - v.minY) / (top - v.minY)
        if abs(x - 0.5) < 0.03 { x = 0.5 }
        if y > 0.95 { y = 1 }
        grip = nil; spot = CGPoint(x: min(max(x, 0), 1), y: min(max(y, 0.05), 1)); refreshRoot(); place()
    }
    func resetSpot() { UserDefaults.standard.removeObject(forKey: "spot"); refreshRoot(); place() }
}
