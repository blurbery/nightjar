import SwiftUI

/// Works out which addresses are finished as you type or paste.
enum AddressEntry {
    /// A comma, semicolon or new line ends an address, and so does a space after one.
    /// "Sam <sam@example.com>" gives just the address.
    static func split(_ typed: String) -> (done: [String], rest: String) {
        if typed.contains("<") {
            let end = typed.trimmingCharacters(in: .whitespacesAndNewlines).last
            guard let end, ">,;".contains(end) || typed.hasSuffix("\n") else { return ([], typed) }
            let people = MailContact.parse(typed.replacing(/[;\n]/, with: ","))
            return people.isComplete ? (people.contacts.map(\.address), "") : ([], typed)
        }
        var parts = typed.split(omittingEmptySubsequences: false) { ",;\n".contains($0) }.map(String.init)
        let last = parts.popLast() ?? ""
        var done = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }, rest = last
        while let space = rest.firstIndex(where: \.isWhitespace) {
            let word = rest[..<space]
            // A space before any "@" may be part of a name, so it waits.
            guard word.isEmpty || word.contains("@") else { break }
            if !word.isEmpty { done.append(String(word)) }
            rest = String(rest[rest.index(after: space)...])
        }
        return (done, rest)
    }
}

/// Addresses as pills, with room to type the next one. The text it edits stays a plain list with commas.
struct AddressField: View {
    let title: String
    @Binding var text: String
    let known: AddressBook
    /// Return with nothing typed.
    let next: () -> Void
    @State private var done: [String]
    @State private var typed = Self.start
    /// Tapped once. Tapping again, or the delete key, removes it.
    @State private var chosen: Int?
    @State private var suggested = Suggestions()
    @FocusState private var isFocused: Bool

    /// An invisible first character, because the keyboard only reports its delete key when there is something to delete.
    private static let start = "\u{200B}"
    private var typing: String { typed.replacing(Self.start, with: "") }

    init(title: String, text: Binding<String>, known: AddressBook = AddressBook(), next: @escaping () -> Void) {
        self.title = title
        self.known = known
        _text = text
        self.next = next
        _done = State(initialValue: Draft().recipients(text.wrappedValue))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            field
            if isFocused { suggestions }
        }
        .onChange(of: typed) {
            edited()
            suggested.typed(typing, from: known, leavingOut: done)
        }
        .onChange(of: known) { suggested.learned(typing, from: known, leavingOut: done) }
        .onChange(of: isFocused) { if !isFocused { finish(); chosen = nil } }
    }

    /// People you have written to before who match what is typed so far. Nothing is added until one is tapped.
    @ViewBuilder private var suggestions: some View {
        ForEach(suggested.people, id: \.address) { person in
            Button { choose(person) } label: {
                VStack(alignment: .leading, spacing: 1) {
                    if person.name != person.address { Text(person.name).font(.subheadline.weight(.semibold)) }
                    Text(person.address).font(person.name == person.address ? .subheadline : .footnote).foregroundStyle(person.name == person.address ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.nightjarGrey)).truncationMode(.middle)
                }
                .lineLimit(1).padding(.leading, 42).padding(.trailing, 14)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine).accessibilityHint("Adds this address")
        }
    }

    private func choose(_ person: MailContact) {
        done.append(person.address)
        typed = Self.start
        isFocused = true
        save()
    }

    private var field: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(title).font(.subheadline).foregroundStyle(Color.nightjarGrey).frame(minWidth: 28, minHeight: 48, alignment: .leading).accessibilityHidden(true)
            Flow(spacing: 6, lastWidth: typing.isEmpty ? 40 : 150) {
                ForEach(Array(done.enumerated()), id: \.offset) { index, address in pill(address, index) }
                TextField(title, text: $typed, prompt: Text(verbatim: ""))
                    .textContentType(.emailAddress).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.next).focused($isFocused)
                    .onSubmit { if typing.isEmpty { next() } else { finish(); isFocused = true } }
                    .accessibilityLabel(title).accessibilityValue(typing)
                    .frame(minHeight: 32)
            }
            .padding(.vertical, 8)
        }
        .padding(.leading, 14).padding(.trailing, 8)
        .contentShape(.rect)
        .onTapGesture { isFocused = true }
    }

    private func pill(_ address: String, _ index: Int) -> some View {
        let isChosen = chosen == index, isGood = MailContact.isAddress(address)
        return Button { if isChosen { remove(index) } else { chosen = index; isFocused = true } } label: {
            HStack(spacing: 5) {
                if !isGood { Image(systemName: "exclamationmark").fontWeight(.black).foregroundStyle(isChosen ? .nightjarBase : Color.nightjarOrange) }
                Text(address).lineLimit(1).truncationMode(.middle)
                if isChosen { Image(systemName: "xmark").font(.caption.weight(.bold)) }
            }
            .font(.subheadline)
            .foregroundStyle(isChosen ? AnyShapeStyle(Color.nightjarBase) : AnyShapeStyle(.primary))
            .padding(.horizontal, 11).padding(.vertical, 5).frame(minHeight: 32)
            .background(isChosen ? Color.nightjarButton : isGood ? .nightjarPill : .clear, in: .capsule)
            .overlay { if !isGood { Capsule().strokeBorder(Color.nightjarOrange, lineWidth: 1.5) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isGood ? address : "\(address), not a full email address")
        .accessibilityHint("Double tap twice to remove")
        .accessibilityAction(named: "Remove") { remove(index) }
    }

    private func edited() {
        guard typed.hasPrefix(Self.start) else {
            if typed.isEmpty, !done.isEmpty {
                // Delete with nothing typed: the first press picks the last address, the next removes it.
                if let chosen { remove(chosen) } else { chosen = done.count - 1 }
            }
            typed = Self.start + typing
            return save()
        }
        if !typing.isEmpty { chosen = nil }
        let (new, rest) = AddressEntry.split(typing)
        if !new.isEmpty || rest != typing {
            done += new
            typed = Self.start + rest
        }
        save()
    }

    private func finish() {
        let (new, rest) = AddressEntry.split(typing + "\n")
        let left = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        done += new + (left.isEmpty ? [] : [left])
        typed = Self.start
        save()
    }

    private func remove(_ index: Int) {
        guard done.indices.contains(index) else { return }
        done.remove(at: index)
        chosen = nil
        save()
    }

    private func save() {
        let all = (done + [typing.trimmingCharacters(in: .whitespaces)]).filter { !$0.isEmpty }.joined(separator: ", ")
        if text != all { text = all }
    }
}

/// Lays views out in lines, like words. The last one takes what is left of its line.
private struct Flow: Layout {
    let spacing: CGFloat
    /// The least room for the last one before it moves to a new line.
    let lastWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width, frames = frames(subviews, width)
        return CGSize(width: width, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Void) {
        for (view, frame) in zip(subviews, frames(subviews, bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(_ subviews: Subviews, _ width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0
        return subviews.indices.map { index in
            let isLast = index == subviews.count - 1
            var size = subviews[index].sizeThatFits(isLast ? ProposedViewSize(width: lastWidth, height: nil) : .unspecified)
            size.width = min(isLast ? lastWidth : size.width, width)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            if isLast { size.width = max(size.width, width - x) }
            defer { x += size.width + spacing; line = max(line, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
