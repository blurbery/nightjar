import SwiftUI

/// Down the left of the menu: whose mail this is, and Settings.
struct AccountRail: View {
    static let width: CGFloat = 52
    let store: MailStore
    let session: Session
    /// Shows or hides the folders beside it. Nil where the menu as a whole opens and closes.
    var toggleFolders: (() -> Void)?
    var showsFolders = true
    let openSettings: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            ProfilePhoto(photo: store.photo, address: store.address)
                .padding(3).overlay { Circle().strokeBorder(Color.opalButton, lineWidth: 2) }
            Spacer(minLength: 0)
            if let toggleFolders {
                Button(showsFolders ? "Hide folders" : "Show folders", systemImage: "sidebar.left", action: toggleFolders)
                    .labelStyle(.iconOnly).font(.system(size: 20)).foregroundStyle(Color.opalMenuInk).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect)
            }
            Button("Settings", systemImage: "gearshape", action: openSettings)
                .labelStyle(.iconOnly).font(.system(size: 21)).foregroundStyle(Color.opalMenuInk).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect)
        }
        .padding(.top, 18).padding(.bottom, 16)
        .frame(width: Self.width)
        .background(Color.opalVeil(light: 0.03, dark: 0.035))
        .overlay(alignment: .trailing) { Rectangle().fill(Color.opalVeil(light: 0.08, dark: 0.08)).frame(width: 0.5) }
    }
}
