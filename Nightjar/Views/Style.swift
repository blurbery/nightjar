import SwiftUI

/// The app's tones. Email sits on the brightest surface, or the darkest at night, and what is beside it is quieter.
/// Every pairing used for text has a contrast of at least 4.5:1.
extension Color {
    /// The list and the open email. Pure black at night, and the surfaces on it are plain greys. An email redrawn for dark mode uses the same black.
    static let nightjarBase = Color(light: 0xFFFFFF, dark: 0x000000)
    /// The sidebar and menu.
    static let nightjarSide = Color(light: 0xF5F5F7, dark: 0x141414)
    /// Fields and buttons that sit on the page.
    static let nightjarRaised = Color(light: 0xEDEDF1, dark: 0x222226)
    /// The email that is open or ticked, and label tags.
    static let nightjarSelected = Color(light: 0xEFEFF3, dark: 0x212124)
    /// The page for writing an email, and the card for its addresses, always one step apart.
    static let nightjarSheet = Color(light: 0xFFFFFF, dark: 0x141414)
    static let nightjarCard = Color(light: 0xF5F5F7, dark: 0x212124)
    /// An address that has been entered.
    static let nightjarPill = Color(light: 0xE2E2E7, dark: 0x35353A)
    /// Previews, times and other quieter words.
    static let nightjarGrey = Color(light: 0x60616A, dark: 0xAAAEB8)
    static let nightjarUnread = Color(light: 0x1677D5, dark: 0x5DB1FF)
    static let nightjarEmphasis = Color(light: 0x32313C, dark: 0xDDDDE4)
    /// Orange for words. The brighter one is only for marks, because it is too pale to read on white.
    static let nightjarOrangeText = Color(light: 0xA83C0C, dark: 0xFF9C78)
    /// Words for something that can't be taken back.
    static let nightjarRed = Color(light: 0xC4231C, dark: 0xFF8A80)
    static let nightjarOrange = Color(red: 1, green: 0.48, blue: 0.30)
    /// Filled actions reverse with the page. Their foreground is always nightjarBase.
    static let nightjarButton = Color(light: 0x141416, dark: 0xFFFFFF)
    /// Keep the list distinct from the reading page and the selected message easy to follow.
    static let inboxSurface = Color(light: 0xF5F6F8, dark: 0x151619)
    static let inboxSelection = Color(light: 0xE2E6EB, dark: 0x292B30)
    /// The menu's own tones. It is black at night.
    static let nightjarMenu = Color(light: 0xF5F5F7, dark: 0x000000)
    static let nightjarMenuInk = Color(light: 0x1C1B22, dark: 0xEDEDF0)
    static let nightjarMenuQuiet = Color(light: 0x62606E, dark: 0x9E9EA6)

    /// A little black by day, or a little white at night, over whatever is behind.
    static func nightjarVeil(light: Double, dark: Double) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: dark) : UIColor(white: 0, alpha: light) })
    }

    private init(light: Int, dark: Int) {
        self.init(uiColor: UIColor { UIColor(hex: $0.userInterfaceStyle == .dark ? dark : light) })
    }
}

private extension UIColor {
    convenience init(hex: Int) {
        self.init(red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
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
            .padding(.horizontal, 6).padding(.vertical, 1).background(isOnSelected ? Color.nightjarBase : .nightjarSelected, in: .capsule)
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
                    .labelStyle(.iconOnly).buttonStyle(.plain).font(.footnote.weight(.semibold)).foregroundStyle(Color.nightjarGrey).frame(width: 44, height: 44).contentShape(.rect).modifier(slide.undone)
            }
            .padding(.leading, 14)
            .background { RoundedRectangle(cornerRadius: 14).fill(Color.nightjarSelected).modifier(slide.stretched) }
        }
    }
}

/// An empty screen, with the app's folded bird.
struct EmptyScreen: View {
    let title: String, text: String

    var body: some View {
        ContentUnavailableView {
            Label { Text(title) } icon: { Image(.logo).resizable().scaledToFit().frame(width: 64, height: 64) }
        } description: { Text(text) }
    }
}

/// Initials for the sender profile and accounts without a photo.
struct Avatar: View {
    let name: String
    var size: CGFloat = 38

    var body: some View {
        Circle().fill(Color.nightjarRaised)
            .overlay {
                Text(initials).font(size >= 60 ? .title.weight(.semibold) : .subheadline.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.4).padding(3).foregroundStyle(Color.nightjarEmphasis)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var bare: Substring { name.hasPrefix("To: ") ? name.dropFirst(4) : name[...] }
    var initials: String {
        let letters = bare.split(whereSeparator: \.isWhitespace).compactMap { $0.first { $0.isLetter || $0.isNumber } }
        guard let first = letters.first else { return "?" }
        if letters.count > 1, let last = letters.last { return String([first, last]).uppercased() }
        return String(first).uppercased()
    }
}

/// The account's Google photo, or its initial until there is one.
struct ProfilePhoto: View {
    let photo: Data?
    let address: String

    var body: some View {
        if let image = photo.flatMap(UIImage.init) {
            Image(uiImage: image).resizable().scaledToFill().grayscale(1).frame(width: 38, height: 38).clipShape(.circle).accessibilityHidden(true)
        } else { Avatar(name: address) }
    }

    static func barIcon(_ photo: Data?) -> Image {
        barPhoto(photo).map { Image(uiImage: $0) } ?? Image(systemName: "person.crop.circle")
    }

    /// Bars take only plain images and ignore effects, so the photo is drawn first as a circle without its colours.
    static func barPhoto(_ photo: Data?) -> UIImage? {
        guard let image = photo.flatMap(UIImage.init) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
        return UIGraphicsImageRenderer(bounds: bounds).image { context in
            UIBezierPath(ovalIn: bounds).addClip()
            image.draw(in: bounds)
            UIColor.gray.setFill()
            context.fill(bounds, blendMode: .saturation)
        }
        .withRenderingMode(.alwaysOriginal)
    }
}
