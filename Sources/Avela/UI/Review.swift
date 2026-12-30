import Carbon.HIToolbox
import SwiftUI

/// “Tab to send”, right beside the button it is about. Nothing happens until the
/// person presses Tab, clicks it or says yes. When the ring runs out it's a no.
@MainActor
final class Review {
    /// Seconds to answer in.
    nonisolated static let time = 10.0
    private let panel = FloatingPanel(size: CGSize(width: 420, height: 60))
    private var tab: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var question: Agent.Question?
    private var since = Date.distantPast
    /// When the person last pressed another key. A Tab in the middle of typing
    /// was meant for what they type in.
    var typed = Date.distantPast
    var onApproval: () -> Void = {}

    /// `spot` is in screen points. Without one it goes below the pill.
    func show(_ question: Agent.Question, at spot: CGPoint?, below: CGPoint) {
        close()
        self.question = question
        since = .now
        let view = NSHostingView(rootView: ReviewView(words: question.words) { [weak self] in guard self?.question?.id == question.id else { return }; self?.answer($0) })
        // Measured first. Without sizing options it has no size to tell.
        let size = view.fittingSize
        view.sizingOptions = []
        panel.contentView = view
        panel.level = .question
        var at = spot.map { CGPoint(x: $0.x + 6, y: $0.y + 14) } ?? CGPoint(x: below.x - size.width / 2, y: below.y - size.height)
        let screen = NSScreen.screens.first { $0.frame.contains(spot ?? below) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            at.x = max(area.minX + 6, min(at.x, area.maxX - size.width - 6))
            // Above the button if there's room, or else below it.
            if at.y + size.height > area.maxY { at.y = (spot?.y ?? at.y) - size.height - 16 }
            at.y = max(area.minY + 6, at.y)
        }
        panel.setFrame(CGRect(origin: at, size: size), display: true)
        panel.orderFrontRegardless()
        listen()
    }
    var frame: CGRect { panel.isVisible ? panel.frame : .zero }
    func close() {
        if let tab { UnregisterEventHotKey(tab) }
        if let handler { RemoveEventHandler(handler) }
        (tab, handler, question) = (nil, nil, nil)
        panel.orderOut(nil)
    }
    private func answer(_ yes: Bool) {
        guard !yes || Date.now.timeIntervalSince(since) > 0.5 else { return }
        let asked = question
        if yes, asked != nil { onApproval() }
        close()
        asked?.answer(yes)
    }
    /// The same event macOS sends for the shortcut, for tests. No key is pressed.
    func rehearse() -> Bool {
        var event: EventRef?, id = EventHotKeyID(signature: 0x4156_4C41, id: 2)
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
        return tab != nil && SendEventToEventTarget(event, GetEventDispatcherTarget()) == noErr
    }
    private func pressed() {
        // Nobody reads and decides that fast.
        guard Self.meant(shown: Date.now.timeIntervalSince(since), typed: Date.now.timeIntervalSince(typed)) else { return }
        answer(true)
    }
    nonisolated static func meant(shown: Double, typed: Double) -> Bool { shown > 0.5 && typed > 1.2 }

    /// Tab belongs to the question only while it is open.
    private func listen() {
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetEventDispatcherTarget(), { _, event, me in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard id.signature == 0x4156_4C41, id.id == 2, let me else { return OSStatus(eventNotHandledErr) }
            let review = Unmanaged<Review>.fromOpaque(me).takeUnretainedValue()
            MainActor.assumeIsolated { review.pressed() }
            return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        RegisterEventHotKey(UInt32(kVK_Tab), 0, EventHotKeyID(signature: 0x4156_4C41, id: 2), GetEventDispatcherTarget(), 0, &tab)
    }
}

struct ReviewView: View {
    let words: String
    let answer: (Bool) -> Void
    @State private var start = Date.now
    var body: some View {
        HStack(spacing: 8) {
            Button { answer(true) } label: {
                HStack(spacing: 8) {
                    TimelineView(.animation) { now in
                        let left = max(0, 1 - now.date.timeIntervalSince(start) / Review.time)
                        ZStack {
                            Circle().stroke(.white.opacity(0.25), lineWidth: 2.5)
                            Circle().trim(from: 1 - left, to: 1)
                                .stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                    }
                    .frame(width: 15, height: 15)
                    .padding(.leading, 5)
                    .accessibilityHidden(true)
                    Text(words).font(.system(size: 14, weight: .medium))
                        .frame(maxWidth: 520).fixedSize(horizontal: false, vertical: true).lightsUp(from: 0.88)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.lit)
            Button { answer(false) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .lightsUp()
                    .frame(width: 20, height: 20).contentShape(.circle)
            }
            .buttonStyle(.lit)
            .help("Don’t (Esc)")
            .accessibilityLabel("Don’t")
        }
        .foregroundStyle(.white)
        .padding(.leading, 6)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .frame(minHeight: 32)
        .background(Color(red: 0.02, green: 0.02, blue: 0.027), in: RoundedRectangle(cornerRadius: 16))
        .overlay(Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.7))
        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        .padding(12)
        .fixedSize()
    }
}
