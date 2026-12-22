import SwiftUI

extension Color {
    static let opalOrange = Color(red: 1, green: 0.48, blue: 0.30)
    /// Behind white symbols and text, so it stays deep enough to read in dark mode.
    static let opalButton = Color(red: 0.42, green: 0.27, blue: 0.91)
}

extension ShapeStyle where Self == LinearGradient {
    static var opal: LinearGradient {
        LinearGradient(colors: [Color(red: 0.26, green: 0.47, blue: 0.96), Color(red: 0.61, green: 0.27, blue: 0.93)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A sender's initial on a colour that stays the same between launches.
struct Avatar: View {
    let name: String
    var isChecked = false
    private static let colors: [Color] = [.purple, .teal, .red, .blue, .brown, .pink, .indigo, .gray]

    var body: some View {
        ZStack {
            Circle().fill(isChecked ? AnyShapeStyle(.opal) : AnyShapeStyle(color.gradient))
            if isChecked { Image(systemName: "checkmark").fontWeight(.bold) } else { Text(initial).fontWeight(.semibold) }
        }
        .foregroundStyle(.white)
        .frame(width: 38, height: 38)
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
