import SwiftUI

/// The app's tones. Email sits on the brightest surface, or the darkest at night, and what is beside it is quieter.
/// Every pairing used for text has a contrast of at least 4.5:1.
extension Color {
    /// The list and the open email. Pure black at night, and the surfaces on it are plain greys. An email redrawn for dark mode uses the same black.
    static let opalBase = Color(light: 0xFFFFFF, dark: 0x000000)
    /// The sidebar and menu.
    static let opalSide = Color(light: 0xF5F4FA, dark: 0x141414)
    /// Fields and buttons that sit on the page.
    static let opalRaised = Color(light: 0xEEEDF5, dark: 0x212121)
    /// The email that is open or ticked, and label tags.
    static let opalSelected = Color(light: 0xECE7FF, dark: 0x2A2350)
    /// The page for writing an email, and the card for its addresses, always one step apart.
    static let opalSheet = Color(light: 0xFFFFFF, dark: 0x141414)
    static let opalCard = Color(light: 0xF5F4FA, dark: 0x212121)
    /// An address that has been entered.
    static let opalPill = Color(light: 0xE4DCFF, dark: 0x352C63)
    /// Previews, times and other quieter words.
    static let opalGrey = Color(light: 0x62606E, dark: 0xA3A1B0)
    /// Orange for words. The brighter one is only for marks, because it is too pale to read on white.
    static let opalOrangeText = Color(light: 0xA83C0C, dark: 0xFF9C78)
    /// Words for something that can't be taken back.
    static let opalRed = Color(light: 0xC4231C, dark: 0xFF8A80)
    static let opalOrange = Color(red: 1, green: 0.48, blue: 0.30)
    /// Behind white symbols and text, so it stays deep enough to read in dark mode.
    static let opalButton = Color(red: 0.42, green: 0.27, blue: 0.91)

    /// The menu's own tones. It is black at night. Its only colour is the glow in a corner.
    static let opalMenu = Color(light: 0xF5F4FA, dark: 0x000000)
    static let opalMenuInk = Color(light: 0x1C1B22, dark: 0xEDEDF0)
    static let opalMenuQuiet = Color(light: 0x62606E, dark: 0x9E9EA6)

    /// A little black by day, or a little white at night, over whatever is behind.
    static func opalVeil(light: Double, dark: Double) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: dark) : UIColor(white: 0, alpha: light) })
    }

    private init(light: Int, dark: Int) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

extension Date {
    /// When an email arrived, on one line: "Today, 10:47 PM", "Mon, 10:47 PM", "22 Dec, 10:47 PM", with the year for older mail.
    func inFull(now: Date = .now) -> String {
        let calendar = Calendar.current, time = formatted(date: .omitted, time: .shortened)
        if calendar.isDate(self, inSameDayAs: now) { return "Today, \(time)" }
        if self < now, self > now.addingTimeInterval(-6 * 86_400) { return "\(formatted(.dateTime.weekday(.abbreviated))), \(time)" }
        if calendar.isDate(self, equalTo: now, toGranularity: .year) { return "\(formatted(.dateTime.day().month(.abbreviated))), \(time)" }
        return "\(formatted(date: .abbreviated, time: .omitted)), \(time)"
    }
}

/// One of your own labels.
struct LabelTag: View {
    let name: String
    var isOnSelected = false

    var body: some View {
        Text(name).font(.caption2.weight(.semibold)).foregroundStyle(.tint).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 1).background(isOnSelected ? Color.opalBase : .opalSelected, in: .capsule)
    }
}

/// Says something once, in the way of nothing.
struct TipRow: View {
    let tip: Tip
    let settings: AppSettings
    /// Always as tall as two lines, where its width changes, so what is below doesn't hop as the words wrap.
    var keepsHeight = false
    /// In an email on a wide screen, how this slides when the email changes width.
    var slide = Moved()

    var body: some View {
        if !settings.doneTips.contains(tip) {
            HStack(spacing: 8) {
                Image(systemName: "hand.tap").foregroundStyle(.tint).accessibilityHidden(true)
                ZStack(alignment: .leading) {
                    if keepsHeight { Text(verbatim: "\n").hidden() }
                    Text(tip.text)
                }
                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("Close tip", systemImage: "xmark") { withAnimation(.snappy) { settings.finish(tip) } }
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.footnote.weight(.semibold)).foregroundStyle(Color.opalGrey).frame(width: 44, height: 44).contentShape(.rect).modifier(slide.undone)
            }
            .padding(.leading, 14)
            .background { RoundedRectangle(cornerRadius: 14).fill(Color.opalSelected).modifier(slide.stretched) }
        }
    }
}

/// An empty screen, with the app's own envelope.
struct EmptyScreen: View {
    let title: String, text: String

    var body: some View {
        ContentUnavailableView {
            Label { Text(title) } icon: { Image(.logo).resizable().scaledToFit().frame(width: 64, height: 64) }
        } description: { Text(text) }
    }
}

extension ShapeStyle where Self == LinearGradient {
    static var opal: LinearGradient {
        LinearGradient(colors: [Color(red: 0.23, green: 0.42, blue: 0.90), Color(red: 0.56, green: 0.25, blue: 0.90)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A sender's initial on a colour that stays the same between launches.
struct Avatar: View {
    let name: String
    var isChecked = false
    var size: CGFloat = 38
    private static let colors: [Color] = [.purple, .teal, .red, .blue, .brown, .pink, .indigo, .gray]

    var body: some View {
        ZStack {
            Circle().fill(isChecked ? AnyShapeStyle(.opal) : AnyShapeStyle(color.gradient))
            if isChecked { Image(systemName: "checkmark").fontWeight(.bold) } else { Text(initial).fontWeight(.semibold) }
        }
        .font(size > 38 ? .title.weight(.semibold) : nil)
        .foregroundStyle(.white)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var bare: Substring { name.hasPrefix("To: ") ? name.dropFirst(4) : name[...] }
    private var initial: String { bare.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "?" }
    private var color: Color { Self.colors[bare.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % Self.colors.count }] }
}

/// The account's Google photo, or its initial until there is one.
struct ProfilePhoto: View {
    let photo: Data?
    let address: String

    var body: some View {
        if let image = photo.flatMap(UIImage.init) {
            Image(uiImage: image).resizable().scaledToFill().frame(width: 38, height: 38).clipShape(.circle).accessibilityHidden(true)
        } else { Avatar(name: address) }
    }

    /// Bars take only plain images, so the photo is drawn as a circle first.
    static func barIcon(_ photo: Data?) -> Image {
        guard let image = photo.flatMap(UIImage.init) else { return Image(systemName: "person.crop.circle") }
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        let round = UIGraphicsImageRenderer(bounds: bounds).image { _ in
            UIBezierPath(ovalIn: bounds).addClip()
            image.draw(in: bounds)
        }
        return Image(uiImage: round.withRenderingMode(.alwaysOriginal))
    }
}
