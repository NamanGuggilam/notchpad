import SwiftUI

/// The one accent: a cool glass blue (the old clay orange is gone).
let accent = Color(red: 0.56, green: 0.78, blue: 1.0)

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
        // With another notch app installed the cutout is its button, so NotchPad always keeps a strip beside it to open from.
        return w == 0 ? (SideButtons.otherNotchInstalled ? 20 : 0) : w + 22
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
                // Open: floating page buttons, and under them the page on its own Liquid Glass card.
                if contentMounted || state.isOpen || state.warm {
                    OpenContent()
                        .padding(.top, cardTop)
                        .opacity(state.isOpen ? 1 : 0)
                        .scaleEffect(state.isOpen ? 1 : 0.94, anchor: .top)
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
                // Out of the way while the other notch app (another notch app) has the notch, so its animation shows.
                .opacity(state.yielding && !state.isOpen ? 0 : 1)
                .animation(.easeOut(duration: 0.14), value: state.yielding)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .tint(accent)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: earWidth)
        .onAppear {
            state.closedSize = hotSize
            // Built shortly after launch, not on the first opening.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { contentMounted = true }
        }
        .onChange(of: state.isOpen) { _, open in
            // Once built, the open view stays (invisible while closed). Taking it down after each close meant
            // every opening rebuilt all of it, and for a moment nothing showed.
            if open { contentMounted = true }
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

/// The open notch: a row of floating buttons (each its own small glass circle), and under it the page on a glass
/// card of its own. There are three cards, one per size (the clock's, an ordinary page's, Claude's), and turning
/// to a page of another size fades one card out and the other in. Nothing is resized while it is on screen: a
/// card changing size frame by frame, with a page inside it, is what made turning pages stutter.
struct OpenContent: View {
    @EnvironmentObject var state: NotchState
    /// The Claude card stays in place once visited (hidden on other pages), so its terminal is not rebuilt and
    /// re-flowed on every page turn.
    @ViewState private var codeMounted = false
    /// The ordinary page last shown, so its card still has it while fading out.
    @ViewState private var pageTab = NotchTab.notes
    @ViewState private var pageMounted = false

    enum Slot { case clock, page, code }
    static func slot(_ tab: NotchTab) -> Slot { tab == .clock ? .clock : tab == .code ? .code : .page }
    private var slot: Slot { Self.slot(state.tab) }

    /// A card's height: what is left of the open size under the notch and the row of buttons.
    private func cardSize(_ open: CGSize) -> CGSize {
        CGSize(width: open.width, height: open.height - state.notchSize.height - NotchState.cardGap - NotchState.barSpace)
    }

    /// Where the cards start, measured from the top of the screen.
    private var lift: CGFloat { state.notchSize.height + NotchState.cardGap + NotchState.barSpace }

    var body: some View {
        VStack(spacing: NotchState.barGap) {
            // The row changes at once, with no animation: a label caught half-way through growing was left cut off.
            FloatingBar().frame(height: NotchState.barHeight).transaction { $0.animation = nil }
            ZStack(alignment: .top) {
                // Each card stays in place once shown and is only faded and scaled, never put in and taken out:
                // a card being inserted mid-animation could be left invisible (pages came up empty).
                ClockPage().modifier(HoverCard(size: cardSize(NotchState.clockSize), lift: lift))
                    .modifier(SlotShown(on: slot == .clock))
                if pageMounted || slot == .page {
                    ZStack(alignment: .top) {
                        PageBody(tab: slot == .page ? state.tab : pageTab)
                            .id(slot == .page ? state.tab : pageTab)
                            .transition(.opacity)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 16)
                    .modifier(HoverCard(size: cardSize(NotchState.normalSize), lift: lift))
                    .modifier(SlotShown(on: slot == .page))
                }
                if codeMounted || slot == .code {
                    CodeView()
                        .padding(.horizontal, 18).padding(.vertical, 16)
                        .modifier(HoverCard(size: cardSize(state.codeFullSize), lift: lift))
                        .modifier(SlotShown(on: slot == .code))
                }
            }
            .animation(.smooth(duration: 0.26), value: slot)
            .animation(.easeOut(duration: 0.16), value: state.tab)
            .overlay(alignment: .top) {
                if state.fileDragActive {
                    DropZones().padding(14).frame(width: state.openSize.width, height: cardSize(state.openSize).height).transition(.opacity)
                }
            }
        }
        .foregroundStyle(.white)
        .onAppear {
            if state.tab == .code { codeMounted = true }
            if slot == .page { pageTab = state.tab; pageMounted = true }
        }
        .onChange(of: state.tab) { _, tab in
            if tab == .code { codeMounted = true }
            if Self.slot(tab) == .page { pageTab = tab; pageMounted = true }
        }
    }
}

/// A card that is on screen or not: faded and slightly scaled, and out of the pointer's way while not.
struct SlotShown: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        content.opacity(on ? 1 : 0).scaleEffect(on ? 1 : 0.97, anchor: .top).allowsHitTesting(on)
    }
}

/// A page's own glass card, at a fixed size, with its shadow as a separate layer behind it.
struct HoverCard: ViewModifier {
    let size: CGSize
    /// How far the card's top is below the top of the screen (the round side buttons are placed from there).
    let lift: CGFloat
    func body(content: Content) -> some View {
        content
            .frame(width: size.width, height: size.height, alignment: .top)
            .background(alignment: .top) { Aurora().frame(height: min(size.height, Aurora.depth)) }
            .modifier(GlassCard(radius: 30))
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
            .background(CardShadow(radius: 30))
            // Each card carries its own round side buttons, so they are always exactly beside it: placed once,
            // never slid from one card's width to another's (that sliding could be cut short and leave them off).
            .overlay(alignment: .top) {
                SideButtons(panelWidth: size.width).fixedSize().padding(.top, -lift)
            }
    }
}

/// The colour across the top of a card: deep blue, through near-black and a dark red, to warm tan and olive (the
/// gradient of another notch app's window, which the owner asked for here), fading out downwards into the glass.
struct Aurora: View {
    static let depth: CGFloat = 120
    static let stops: [Gradient.Stop] = [
        .init(color: Color(red: 0.12, green: 0.21, blue: 0.36), location: 0),
        .init(color: Color(red: 0.05, green: 0.06, blue: 0.10), location: 0.28),
        .init(color: Color(red: 0.29, green: 0.13, blue: 0.11), location: 0.46),
        .init(color: Color(red: 0.53, green: 0.39, blue: 0.30), location: 0.66),
        .init(color: Color(red: 0.42, green: 0.35, blue: 0.36), location: 0.78),
        .init(color: Color(red: 0.36, green: 0.33, blue: 0.21), location: 1),
    ]
    var body: some View {
        LinearGradient(stops: Self.stops, startPoint: .leading, endPoint: .trailing)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.75), location: 0.35), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .opacity(0.85)
            .allowsHitTesting(false)
    }
}

/// One ordinary page.
struct PageBody: View {
    let tab: NotchTab
    var body: some View {
        Group {
            switch tab {
            case .home: HomeView()
            case .calendar: CalendarTab()
            case .notes: NotesView()
            case .tasks: TodayView()
            case .clipboard: ClipboardView()
            case .timer: TimerView()
            case .shelf: ShelfView()
            case .clock, .code: Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The row that hovers under the notch: one small glass circle per page (the page you are on carries its name),
/// then Zen's clock while Zen is on, then pin and close. On the clock page it is only dots, with no glass, so
/// that page stays nothing but the time.
struct FloatingBar: View {
    @EnvironmentObject var state: NotchState
    @ObservedObject var zen = ZenState.shared

    var body: some View {
        if state.tab == .clock {
            PageBar(dotsOnly: true)
        } else {
            HStack(spacing: 6) {
                ForEach(zen.on ? ZenState.tabs : NotchTab.pages) { tab in
                    Button { state.tab = tab } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                            if state.tab == tab { Text(tab.title).lineLimit(1).fixedSize() }
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(state.tab == tab ? Color.white : Color.white.opacity(0.7))
                        .padding(.horizontal, state.tab == tab ? 13 : 0)
                        .frame(minWidth: NotchState.barHeight)
                        .frame(height: NotchState.barHeight)
                        .modifier(GlassCard(radius: NotchState.barHeight / 2))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(tab.title)
                }
                if zen.on {
                    HStack(spacing: 8) {
                        ZenClock(showTask: true).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                        Button("End") { ZenState.shared.stop() }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .help("End Zen everywhere")
                    }
                    .padding(.horizontal, 13)
                    .frame(height: NotchState.barHeight)
                    .modifier(GlassCard(radius: NotchState.barHeight / 2))
                }
                FloatButton(icon: state.pinned ? "pin.fill" : "pin", tint: state.pinned ? accent : .white.opacity(0.7),
                            help: state.pinned ? "Unpin (close when the pointer leaves)" : "Pin open") { state.pinned.toggle() }
                FloatButton(icon: "chevron.up", tint: .white.opacity(0.7), help: "Close (Esc)") { NotchController.shared.close() }
            }
        }
    }
}

/// A floating round glass button.
struct FloatButton: View {
    let icon: String
    var tint: Color = .white
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: NotchState.barHeight, height: NotchState.barHeight)
                .modifier(GlassCard(radius: NotchState.barHeight / 2))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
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
