import SwiftUI

/// The one accent: a cool glass blue (the old clay orange is gone).
let accent = Color(red: 0.56, green: 0.78, blue: 1.0)

/// A frame whose size animates while what is inside keeps its own (final) size and is clipped to it.
struct GrowingFrame: ViewModifier, Animatable {
    var size: CGSize
    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(size.width, size.height) }
        set { size = CGSize(width: newValue.first, height: newValue.second) }
    }
    func body(content: Content) -> some View {
        content.frame(width: size.width, height: size.height, alignment: .top).clipped()
    }
}

/// A card's drop shadow alone: the shadow of a solid shape with the shape itself cut away, so nothing shows
/// through the glass.
struct CardShadow: View {
    let radius: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(Color.black)
            .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
            .mask { CardSurround(radius: radius).fill(style: FillStyle(eoFill: true)) }
            .allowsHitTesting(false)
    }
}

/// Everything round a rounded card (out to where its shadow reaches) and not the card.
struct CardSurround: Shape {
    var radius: CGFloat
    func path(in r: CGRect) -> Path {
        var p = Path(r.insetBy(dx: -60, dy: -60))
        p.addPath(Path(roundedRect: r, cornerRadius: radius, style: .continuous))
        return p
    }
}

/// Black shape hugging the top edge: small outward flare at the top, rounded bottom corners.
struct NotchShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in r: CGRect) -> Path {
        let flare = min(8, radius)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + flare, y: r.minY + flare), control: CGPoint(x: r.minX + flare, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + flare, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: r.minX + flare + radius, y: r.maxY), control: CGPoint(x: r.minX + flare, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - flare - radius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - flare, y: r.maxY - radius), control: CGPoint(x: r.maxX - flare, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - flare, y: r.minY + flare))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - flare, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// The visible edge of the notch (down the left side, along the bottom, up the right), as an open path,
/// so it can be drawn as a progress line with `.trim`.
struct NotchOutline: Shape {
    var radius: CGFloat
    var inset: CGFloat = 1
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let flare = min(8, radius)
        let r = rect.insetBy(dx: inset, dy: 0)
        let bottom = r.maxY - inset
        var p = Path()
        p.move(to: CGPoint(x: r.minX + flare, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + flare, y: bottom - radius))
        p.addQuadCurve(to: CGPoint(x: r.minX + flare + radius, y: bottom), control: CGPoint(x: r.minX + flare, y: bottom))
        p.addLine(to: CGPoint(x: r.maxX - flare - radius, y: bottom))
        p.addQuadCurve(to: CGPoint(x: r.maxX - flare, y: bottom - radius), control: CGPoint(x: r.maxX - flare, y: bottom))
        p.addLine(to: CGPoint(x: r.maxX - flare, y: r.minY))
        return p
    }
}

/// Thin glass line around the closed notch that fills from 7 AM to 11 PM: a soft white with a light glow, growing
/// brighter (never coloured) as the next calendar event gets within the hour.
struct DayRing: View {
    var radius: CGFloat
    @ObservedObject var cal = CalendarStore.shared

    private static let dayStart = 7.0, dayEnd = 23.0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let p = progress(at: ctx.date)
            let color = tint(at: ctx.date)
            ZStack {
                NotchOutline(radius: radius).stroke(Color.white.opacity(0.07), lineWidth: 1.5)
                NotchOutline(radius: radius)
                    .trim(from: 0, to: p)
                    .stroke(LinearGradient(colors: [color.opacity(0.75), color, color.opacity(0.85)], startPoint: .leading, endPoint: .trailing), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .shadow(color: Color.white.opacity(0.35), radius: 2.5)
            }
            .animation(.easeInOut(duration: 0.6), value: p)
        }
        .allowsHitTesting(false)
        .help("Day progress")
    }

    private func progress(at now: Date) -> CGFloat {
        let c = Calendar.current.dateComponents([.hour, .minute], from: now)
        let h = Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
        return CGFloat(min(1, max(0, (h - Self.dayStart) / (Self.dayEnd - Self.dayStart))))
    }

    /// Soft white normally; brighter over the last 60 minutes before the next timed event.
    private func tint(at now: Date) -> Color {
        guard let next = cal.upcoming.first(where: { !$0.isAllDay && $0.startDate > now }) else {
            return Color.white.opacity(0.45)
        }
        let minutes = next.startDate.timeIntervalSince(now) / 60
        guard minutes <= 60 else { return Color.white.opacity(0.45) }
        let k = 1 - minutes / 60 // 0 an hour out → 1 at start time
        return Color.white.opacity(0.45 + 0.5 * k)
    }
}

struct RootView: View {
    @EnvironmentObject var state: NotchState
    @ObservedObject var tasks = TasksStore.shared
    @ObservedObject var timer = FocusTimer.shared
    @ObservedObject var term = TerminalHost.shared
    @ObservedObject var music = NowPlaying.shared
    @ObservedObject var zen = ZenState.shared

    // Zen: the closed notch stays plain (no music ears).
    private var showMusic: Bool { music.hasTrack && music.isPlaying && !zen.on }
    @AppStorage("dayRing") private var dayRing = true
    /// Open content stays mounted until the close animation finishes, so it never pops or re-lays out mid-animation.
    @ViewState private var contentMounted = false

    private var radius: CGFloat { 10 }
    /// Where the glass card starts: just under the notch.
    private var cardTop: CGFloat { state.notchSize.height + NotchState.cardGap }

    /// Both ears get the same width so the shape stays centred on the camera.
    /// Zen: the right ear is the Zen clock and nothing else.
    private var earWidth: CGFloat { zen.on ? max(plainEarWidth, (zen.info.until != nil ? 62 : 46) + 22) : plainEarWidth }

    private var plainEarWidth: CGFloat {
        func width(_ items: [CGFloat]) -> CGFloat { items.isEmpty ? 0 : items.reduce(0, +) + CGFloat(items.count - 1) * 7 }
        var left: [CGFloat] = []
        if showMusic { left.append(20) }
        if term.summary.running > 0 { left.append(term.summary.running > 1 ? 26 : 12) }
        if !tasks.pending.isEmpty { left.append(tasks.pending.count > 9 ? 36 : 30) }
        var right: [CGFloat] = []
        if timer.running, !zen.on { right.append(40) }
        if showMusic { right.append(18) }
        let w = max(width(left), width(right))
        return w == 0 ? 0 : w + 22
    }

    private var size: CGSize {
        let n = state.notchSize
        return CGSize(width: n.width + earWidth * 2 + 8, height: n.height)
    }

    /// A message is a glass pill under the notch, wide enough for its words.
    static func peekWidth(_ peek: Peek) -> CGFloat {
        min(max(CGFloat(peek.text.count) * 6.8 + (peek.image != nil || peek.symbol != nil ? 32 : 0) + 44, 150), 440)
    }
    static let peekHeight: CGFloat = 36

    /// What the pointer can land on while closed: the notch, and the message under it when there is one.
    private var hotSize: CGSize {
        guard let peek = state.peek else { return size }
        return CGSize(width: max(size.width, Self.peekWidth(peek)), height: cardTop + Self.peekHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // Open: a rounded Liquid Glass card that drops out from under the notch.
                if contentMounted || state.isOpen {
                    // The page is laid out once, at its final size, and the card grows or shrinks over it: resizing
                    // the page itself every frame is what made changing pages stutter.
                    OpenContent()
                        .frame(width: state.openSize.width, height: state.openSize.height - cardTop, alignment: .top)
                        .transaction(value: state.openSize) { $0.animation = nil }
                        .modifier(GrowingFrame(size: CGSize(width: state.openSize.width, height: state.openSize.height - cardTop)))
                        .modifier(GlassCard(radius: 30))
                        .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                        // The shadow is its own plain shape behind the card. On the card itself it was worked out
                        // again every time anything inside changed (every line the terminal printed).
                        .background(CardShadow(radius: 30))
                        .overlay(alignment: .top) {
                            SideButtons(panelWidth: state.openSize.width)
                                .fixedSize()
                                .padding(.top, -cardTop)
                        }
                        .padding(.top, cardTop)
                        .opacity(state.isOpen ? 1 : 0)
                        .scaleEffect(state.isOpen ? 1 : 0.9, anchor: .top)
                        .animation(state.isOpen ? .spring(response: 0.34, dampingFraction: 0.84) : .easeIn(duration: 0.1), value: state.isOpen)
                        .allowsHitTesting(state.isOpen)
                }

                // A message (Claude finished, a reminder, a new song): a small glass pill under the notch.
                if let peek = state.peek, !state.isOpen {
                    PeekPill(peek: peek)
                        .frame(width: Self.peekWidth(peek), height: Self.peekHeight)
                        .modifier(GlassCard(radius: Self.peekHeight / 2))
                        .shadow(color: .black.opacity(0.25), radius: 12, y: 5)
                        .padding(.top, cardTop)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                        .id(peek.id)
                }

                // The notch itself stays as it is, with its ears.
                ZStack(alignment: .top) {
                    NotchShape(radius: radius).fill(Color.black)
                    ClosedContent(earWidth: earWidth, showMusic: showMusic)
                        .frame(width: size.width, height: size.height, alignment: .top)
                        .clipShape(NotchShape(radius: radius))
                    if state.peek == nil && dayRing {
                        DayRing(radius: radius).transition(.opacity)
                    }
                }
                .frame(width: size.width, height: size.height)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .tint(accent)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: earWidth)
        .animation(.spring(response: 0.46, dampingFraction: 0.8), value: state.openSize)
        .onAppear { state.closedSize = hotSize }
        .onChange(of: state.isOpen) { _, open in
            if open {
                contentMounted = true
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { if !state.isOpen { contentMounted = false } }
            }
        }
        .onChange(of: hotSize) { _, new in state.closedSize = new }
    }
}

/// What sits in the "ears" beside the camera when closed, plus peeks.
struct ClosedContent: View {
    @EnvironmentObject var state: NotchState
    let earWidth: CGFloat
    let showMusic: Bool
    @ObservedObject var tasks = TasksStore.shared
    @ObservedObject var timer = FocusTimer.shared
    @ObservedObject var term = TerminalHost.shared
    @ObservedObject var music = NowPlaying.shared
    @ObservedObject var zen = ZenState.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                HStack(spacing: 7) {
                    if showMusic {
                        ArtworkView(image: music.artwork, size: 20, radius: 5)
                            .transition(.scale.combined(with: .opacity))
                    }
                    if term.summary.running > 0 {
                        ChatStatusDot(summary: term.summary)
                    }
                    if !tasks.pending.isEmpty {
                        Label("\(tasks.pending.count)", systemImage: "checklist")
                            .labelStyle(TightLabel())
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 14)
                .frame(width: earWidth)

                Spacer(minLength: state.notchSize.width)

                HStack(spacing: 7) {
                    Spacer(minLength: 0)
                    if zen.on {
                        ZenClock().fixedSize()
                    } else if timer.running {
                        Text(timer.display).monospacedDigit().foregroundStyle(accent)
                    }
                    if showMusic {
                        AudioBars(playing: music.isPlaying, color: music.tint, bars: 4, height: 13, barWidth: 2.5)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .padding(.trailing, 14)
                .frame(width: earWidth)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(height: state.notchSize.height)
            .opacity(earWidth > 0 ? 1 : 0)

        }
    }
}

/// The words of a message, inside its glass pill.
struct PeekPill: View {
    let peek: Peek
    var body: some View {
        HStack(spacing: 9) {
            if let image = peek.image {
                ArtworkView(image: image, size: 22, radius: 5)
            } else if let symbol = peek.symbol {
                Image(systemName: symbol).foregroundStyle(peek.tint == accent ? Color.white : peek.tint).font(.system(size: 14, weight: .semibold))
            }
            Text(peek.text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(.white).lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, 16)
    }
}

private struct TightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) { configuration.icon; configuration.title }
    }
}

/// Green = chats running, pulsing orange = Claude working, pulsing yellow = needs you, blue ring = finished (unseen).
struct ChatStatusDot: View {
    let summary: TerminalHost.Summary

    private var color: Color {
        if summary.needsYou > 0 { return .yellow }
        if summary.working > 0 { return accent }
        if summary.finished > 0 { return .cyan }
        return .green
    }

    private var pulsing: Bool { summary.needsYou > 0 || summary.working > 0 }

    var body: some View {
        HStack(spacing: 3) {
            TimelineView(.animation(minimumInterval: 1 / 15, paused: !pulsing)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                let k = pulsing ? 0.5 + 0.5 * sin(t * (summary.needsYou > 0 ? 6 : 3.5)) : 1
                ZStack {
                    Circle().fill(color.opacity(0.35)).frame(width: 7 + 5 * k, height: 7 + 5 * k).opacity(pulsing ? 1 - k * 0.6 : 0)
                    Circle().fill(color).frame(width: 7, height: 7)
                }
                .frame(width: 12, height: 12)
            }
            if summary.running > 1 { Text("\(summary.running)") }
        }
        .animation(.easeInOut(duration: 0.3), value: color)
    }
}

struct OpenContent: View {
    @EnvironmentObject var state: NotchState
    @ObservedObject var zen = ZenState.shared
    /// The Claude page stays in place once visited (hidden on other pages), so its terminal is not rebuilt and
    /// re-flowed on every page turn: that was the stutter going to and from it.
    @ViewState private var codeMounted = false
    static let headerHeight: CGFloat = 50

    private var codeArea: CGSize {
        let full = state.codeFullSize
        return CGSize(width: full.width - 36, height: full.height - state.notchSize.height - NotchState.cardGap - Self.headerHeight - 16)
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.tab != .clock {
                HStack(spacing: 8) {
                    PageBar()
                    Spacer(minLength: 8)
                    if zen.on {
                        ZenClock(showTask: true).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                        Button("End") { ZenState.shared.stop() }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .help("End Zen everywhere")
                    }
                    Button {
                        state.pinned.toggle()
                    } label: {
                        Image(systemName: state.pinned ? "pin.fill" : "pin").foregroundStyle(state.pinned ? accent : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(state.pinned ? "Unpin (close when the pointer leaves)" : "Pin open")
                    Button { NotchController.shared.close() } label: {
                        Image(systemName: "chevron.up").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Close (Esc)")
                }
                .frame(height: 26)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 10)
            }

            // One on top of the other, so the old page fades out under the new one without pushing it aside.
            ZStack(alignment: .top) {
                Group {
                switch state.tab {
                case .clock: ClockPage()
                case .home: HomeView()
                case .calendar: CalendarTab()
                case .notes: NotesView()
                case .tasks: TodayView()
                case .code: Color.clear
                case .clipboard: ClipboardView()
                case .timer: TimerView()
                case .shelf: ShelfView()
                }
                }
                // The new page settles in from slightly smaller while the old one melts away.
                .id(state.tab)
                .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94, anchor: .top)).animation(.smooth(duration: 0.34).delay(0.06)),
                                        removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
            .padding(.horizontal, state.tab == .clock ? 0 : 18)
            .padding(.bottom, state.tab == .clock ? 0 : 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .top) {
                if codeMounted || state.tab == .code {
                    CodeView()
                        .frame(width: codeArea.width, height: codeArea.height, alignment: .top)
                        .opacity(state.tab == .code ? 1 : 0)
                        .allowsHitTesting(state.tab == .code)
                }
            }
            if state.tab == .clock { PageBar(dotsOnly: true).padding(.bottom, 9) }
        }
        .foregroundStyle(.white)
        .onAppear { if state.tab == .code { codeMounted = true } }
        .onChange(of: state.tab) { _, tab in if tab == .code { codeMounted = true } }
        .overlay {
            if state.fileDragActive {
                DropZones().padding(14).transition(.opacity)
            }
        }
    }
}

/// Shown over the open panel while files are being dragged.
struct DropZones: View {
    @ObservedObject var term = TerminalHost.shared

    var body: some View {
        HStack(spacing: 12) {
            DropZone(title: "New Claude chat", subtitle: "A folder opens the chat there; files are added to the prompt",
                     icon: "plus.bubble") { term.newChat(with: $0) }
            if let s = term.selected, !s.isShell {
                DropZone(title: "Add to \(s.name)", subtitle: "Pastes the files into this chat's prompt",
                         icon: "text.badge.plus") { term.addToCurrent($0) }
            }
            DropZone(title: "Keep on the shelf", subtitle: "Stays in the notch until you take it off",
                     icon: "tray.and.arrow.down") {
                ShelfStore.shared.add($0)
                NotchController.shared.state.tab = .shelf
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.black.opacity(0.88)))
    }
}

private struct DropZone: View {
    let title: String
    let subtitle: String
    let icon: String
    let onDrop: ([URL]) -> Void
    @ViewState private var targeted = false

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 26, weight: .medium))
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(targeted ? accent : .white)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(accent.opacity(targeted ? 0.16 : 0.05))
                .overlay(RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(targeted ? accent : Color.white.opacity(0.25), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])))
        )
        .scaleEffect(targeted ? 1.02 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: targeted)
        .overlay(DropCatcher(onTarget: { targeted = $0 }, onDrop: onDrop))
    }
}

private struct DropCatcher: NSViewRepresentable {
    let onTarget: (Bool) -> Void
    let onDrop: ([URL]) -> Void

    func makeNSView(context: Context) -> DropCatcherView {
        let v = DropCatcherView()
        v.registerForDraggedTypes(DropReader.types)
        v.onTarget = onTarget; v.onDrop = onDrop
        return v
    }
    func updateNSView(_ v: DropCatcherView, context: Context) { v.onTarget = onTarget; v.onDrop = onDrop }
}

struct TabBar: View {
    @EnvironmentObject var state: NotchState
    @ObservedObject var zen = ZenState.shared

    var body: some View {
        HStack(spacing: 4) {
            if zen.on { Image(systemName: "leaf.fill").font(.system(size: 11)).foregroundStyle(.green).help("Zen is on") }
            // Zen keeps only the tabs for working.
            ForEach(zen.on ? ZenState.tabs : NotchTab.allCases) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { state.tab = tab }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.icon)
                        Text(tab.title).lineLimit(1).fixedSize()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(state.tab == tab ? Color.white.opacity(0.14) : Color.clear)
                    )
                    .foregroundStyle(state.tab == tab ? Color.white : Color.white.opacity(0.6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Shared bits

struct Card<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
    }
}

struct PillButton: View {
    let title: String
    var icon: String? = nil
    var prominent = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(prominent ? accent : Color.white.opacity(0.12)))
            .foregroundStyle(prominent ? Color.black.opacity(0.85) : .white)
        }
        .buttonStyle(.plain)
    }
}

struct FieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)))
    }
}

extension View {
    func fieldStyle() -> some View { modifier(FieldStyle()) }
}

/// `@State` is a SwiftUI macro in the macOS 27 SDK whose plugin only ships with full Xcode.
/// Spelling the property wrapper through a typealias bypasses the macro so this builds with Command Line Tools alone.
typealias ViewState = State
