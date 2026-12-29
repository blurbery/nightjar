import SwiftUI

/// The card for naming a label. A sheet needs one of its own, because it covers the one on the main screen.
struct LabelNamingCard: ViewModifier {
    let store: MailStore
    var isInFront = true

    func body(content: Content) -> some View {
        content.prompt(card, isPresented: Binding { isInFront && store.naming != nil } set: { if !$0 { store.naming = nil } })
    }

    private var card: Prompt {
        let label = store.naming?.label, inside = label?.nested(in: store.labels).count ?? 0
        return Prompt(title: label == nil ? "New label" : "Rename label",
                      text: inside == 0 ? nil : inside == 1 ? "The label inside it is renamed too." : "The \(inside) labels inside it are renamed too.",
                      field: .init(name: "Label name", text: label?.name ?? "") { [naming = store.naming] typed in
                          do {
                              if let label { try await store.rename(label, to: typed) } else {
                                  let made = try await store.createLabel(typed)
                                  // Closed while Gmail was answering, so whatever it was for isn't wanted any more.
                                  if !Task.isCancelled { naming?.then(made) }
                              }
                              return nil
                          } catch { return error.localizedDescription }
                      },
                      choices: [.init(title: "Cancel", role: .cancel), .init(title: label == nil ? "Create" : "Rename")])
    }
}

/// Long press a label in the menu or sidebar to rename it.
struct LabelMenu: ViewModifier {
    let store: MailStore
    let box: Mailbox

    func body(content: Content) -> some View {
        if case .label(let id) = box, let label = store.labels.first(where: { $0.id == id }) {
            content.contextMenu { Button("Rename label…", systemImage: "pencil") { store.naming = LabelNaming(label: label) } }
        } else { content }
    }
}

struct NewLabelButton: View {
    let store: MailStore

    var body: some View {
        Button("New label", systemImage: "plus") { store.naming = LabelNaming() }.labelStyle(.iconOnly).font(.body.weight(.semibold)).foregroundStyle(.tint).frame(width: 44, height: 44).contentShape(.rect)
    }
}

/// The Labels page in Settings.
struct LabelSettings: View {
    let store: MailStore

    var body: some View {
        SettingsPage(title: "Labels") {
            Section {
                ForEach(store.labels) { label in
                    Button { store.naming = LabelNaming(label: label) } label: {
                        HStack {
                            Text(label.name).foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "pencil").foregroundStyle(Color.nightjarGrey).accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .accessibilityHint("Renames this label")
                }
                Button("New label…", systemImage: "plus") { store.naming = LabelNaming() }
            } footer: {
                Text(store.labels.isEmpty ? "Labels group emails any way you like, and show in Gmail everywhere." : "Tap a label to rename it. To delete one, use Gmail.").foregroundStyle(Color.nightjarGrey)
            }
        }
    }
}
