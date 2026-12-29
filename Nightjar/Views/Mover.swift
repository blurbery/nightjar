import SwiftUI

/// Where the parts of the wide layout are: the menu's left edge, the list's left edge and width, and the email's left edge.
struct Places: Equatable {
    var menuX: CGFloat = 0, listX: CGFloat = 0, listWidth: CGFloat = 0, emailX: CGFloat = 0

    /// Each place as far from its start as a whole number of `grain`.
    func snapped(to grain: CGFloat) -> Places {
        var places = self
        places.all = all.map { ($0 / grain).rounded() * grain }
        return places
    }

    /// Where the list ends and the line beside it is.
    var listEnd: CGFloat { listX + listWidth }
    var all: [CGFloat] {
        get { [menuX, listX, listWidth, emailX] }
        set { (menuX, listX, listWidth, emailX) = (newValue[0], newValue[1], newValue[2], newValue[3]) }
    }
}

/// The layout during a move. The list is as wide as it gets and the email's page reaches as far left as it gets, so neither
/// changes size on the way. The list and the email's words are already where they will stop.
struct Laid: Equatable {
    var listX: CGFloat, listWidth: CGFloat, pageX: CGFloat, emailX: CGFloat

    init(_ places: Places) { (listX, listWidth, pageX, emailX) = (places.listX, places.listWidth, places.emailX, places.emailX) }

    /// For a move to somewhere else, from wherever this one had got to.
    func moving(to places: Places) -> Laid {
        var laid = self
        (laid.listX, laid.listWidth, laid.pageX, laid.emailX) = (places.listX, max(listWidth, places.listWidth), min(pageX, places.emailX), places.emailX)
        return laid
    }
}

/// Slides the menu, the list and the email of the wide layout, all from one clock.
///
/// A move costs no layout. First everything is laid out, in one step, as the move needs it, and drawn where it was. Then it
/// only slides, and the list's edge passes over its rows. When it stops it is laid out once more, as it stays. Laying it
/// out in every frame is what would squeeze the words and stutter.
///
/// SwiftUI's own animations aren't used, because a list doesn't pass them on to its rows, and each column would start its
/// own a frame or two apart, which shows where their edges meet.
@MainActor @Observable final class Mover: NSObject {
    /// Where everything is drawn while it moves. Nil at rest.
    private(set) var shown: Places?
    /// How it is laid out meanwhile. Nil at rest.
    private(set) var laid: Laid?
    /// How much of the list's far end is out of sight. It is laid out wider than it shows.
    var cut: CGFloat { laid.flatMap { laid in shown.map { laid.listWidth - $0.listWidth } } ?? 0 }
    var isMoving: Bool { laid != nil }

    @ObservationIgnored private var target = Places()
    /// Where it has got to exactly, and the size of a pixel. It is drawn on whole pixels, because iOS lays out and paints
    /// some of it again whenever it sits differently on them, which costs far more than moving it.
    @ObservationIgnored private var place: Places?
    @ObservationIgnored private var grain: CGFloat = 1
    @ObservationIgnored private var speed = Places()
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var lastTick: CFTimeInterval?

    /// Sets off from `now`, or from wherever the last move had got to. With `isInstant`, such as for Reduce Motion, it is
    /// there at once.
    func move(from now: Places, to: Places, scale: CGFloat, isInstant: Bool) {
        guard !isInstant else { return stop() }
        laid = (laid ?? Laid(now)).moving(to: to)
        if place == nil { (place, shown, speed) = (now, now, Places()) }
        grain = 1 / scale
        target = to
        guard link == nil else { return }
        lastTick = nil
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    /// Leaves everything where the layout says it rests.
    func stop() {
        link?.invalidate()
        (link, place, shown, laid) = (nil, nil, nil, nil)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard var places = place else { return stop() }
        // A frame that came late moves further, so the speed looks the same.
        let step = min(link.targetTimestamp - (lastTick ?? link.targetTimestamp - link.duration), 0.1)
        lastTick = link.targetTimestamp
        var isThere = true
        (places.all, speed.all) = unzip(zip(zip(places.all, speed.all), target.all).map { now, end in
            let next = Self.glide(from: now.0, speed: now.1, to: end, after: step)
            if abs(next.place - end) > 0.4 || abs(next.speed) > 20 { isThere = false }
            return next
        })
        guard !isThere else { return stop() }
        (place, shown) = (places, places.snapped(to: grain))
    }

    private func unzip(_ steps: [(place: CGFloat, speed: CGFloat)]) -> ([CGFloat], [CGFloat]) { (steps.map(\.place), steps.map(\.speed)) }

    /// How quickly it closes on where it is going. A move looks finished in about 0.4 seconds.
    nonisolated static let pull: CGFloat = 16

    /// One step of a spring that never overshoots: where something is and how fast it is going, a moment later. It sets off
    /// gently, slows to a stop, and can be sent somewhere else midway without a jolt.
    nonisolated static func glide(from place: CGFloat, speed: CGFloat, to end: CGFloat, after time: CGFloat) -> (place: CGFloat, speed: CGFloat) {
        let away = place - end, drift = speed + pull * away, fade = exp(-pull * time)
        return (end + (away + drift * time) * fade, (drift - pull * (away + drift * time)) * fade)
    }
}

/// Draws a view where a move has got to. The view is laid out for `rest`, so moving it costs no layout. Reads the move
/// itself, so nothing else is worked out again in each frame.
struct Moved: ViewModifier {
    var mover: Mover?
    var part: KeyPath<Places, CGFloat> = \.emailX
    /// Where it is when nothing moves, and where it is laid out.
    var idle: CGFloat = 0, rest: CGFloat = 0
    var isUndone = false

    /// For a line or a background that spans this view: its far end stays where it is.
    var stretched: Stretched { Stretched(slide: self) }
    /// Holds something inside this view where it is.
    var undone: Moved { Moved(mover: mover, part: part, idle: idle, rest: rest, isUndone: !isUndone) }
    var shift: CGFloat { ((mover?.shown?[keyPath: part] ?? idle) - rest) * (isUndone ? -1 : 1) }

    func body(content: Content) -> some View { content.offset(x: shift) }
}

/// The left edge of the email's page. Where a bar runs along its top, the page keeps beside the list all the way, so the
/// bar's buttons do too. That lays the page out in every frame, which a bar can't avoid. Everything in it then follows by
/// itself, and only the email's words are held (`Held`).
struct PageEdge: ViewModifier {
    var mover: Mover?
    let rest: CGFloat

    func body(content: Content) -> some View { content.padding(.leading, mover?.shown?.emailX ?? rest) }
}

/// Keeps the far end of a line or a background where it is while the view it spans slides.
struct Stretched: ViewModifier {
    let slide: Moved

    func body(content: Content) -> some View { content.padding(.trailing, slide.shift) }
}

/// Keeps words wrapped as they will be once a page that is laid out in every frame has stopped, so they wrap once.
struct Held: ViewModifier {
    let width: CGFloat?

    // Without a minimum it would be as wide as it is held, and what is around it would make room for that.
    func body(content: Content) -> some View { content.frame(width: width, alignment: .leading).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading) }
}

/// A view's own space with some taken off its far end, and `reach` more on the other three sides. Cuts something shorter
/// without laying it out again.
struct Shortened: Shape {
    var by: CGFloat
    var reach: CGFloat = 0

    func path(in rect: CGRect) -> Path { Path(CGRect(x: rect.minX - reach, y: rect.minY - reach, width: rect.width - by + reach, height: rect.height + reach * 2)) }
}

/// What the list's edge does to its parts while it moves. Each reads the move itself.
@MainActor struct ListEdge {
    var mover: Mover?
    /// Whether showing the menu changes the width available for the preview.
    var changesWidth = false

    /// The list itself: cut off where its edge has got to.
    struct Cut: ViewModifier {
        let mover: Mover?
        func body(content: Content) -> some View { content.clipShape(Shortened(by: mover?.cut ?? 0, reach: 2000)) }
    }
    /// Words: they fade out where the edge has got to, which is close to how they look once they are cut to fit.
    struct Faded: ViewModifier {
        let mover: Mover?
        func body(content: Content) -> some View {
            if let cut = mover?.cut, cut > 0 {
                content.mask {
                    HStack(spacing: 0) {
                        Color.black
                        // Narrower near the start and the end of a move, so nothing changes when the fade comes or goes.
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: min(cut, 24))
                    }
                    .padding(.trailing, cut).padding(.init(top: -40, leading: -40, bottom: -40, trailing: 0))
                }
            } else { content }
        }
    }
    /// What sits at the far end: moved in with the edge.
    struct Kept: ViewModifier {
        let mover: Mover?
        func body(content: Content) -> some View { content.offset(x: -(mover?.cut ?? 0)) }
    }
    /// The rest: laid out again to fit, which is cheap for the few things there are.
    struct Fitted: ViewModifier {
        let mover: Mover?
        func body(content: Content) -> some View { content.padding(.trailing, mover?.cut ?? 0) }
    }
    var cut: Cut { Cut(mover: mover) }
    var faded: Faded { Faded(mover: mover) }
    var kept: Kept { Kept(mover: mover) }
    var fitted: Fitted { Fitted(mover: mover) }
}
