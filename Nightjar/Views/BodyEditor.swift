import SwiftUI

/// Looks after the text being written, and connects it to Apple's Format panel.
@MainActor @Observable
final class BodyEditor: NSObject, UITextViewDelegate, UITextFormattingViewController.Delegate, UITextPasteDelegate, UIAdaptivePresentationControllerDelegate {
    private(set) var isFocused = false
    /// While Apple's panel is open, in place of the keyboard.
    private(set) var isFormatting = false {
        didSet {
            guard isFormatting != oldValue, let view else { return }
            // An empty stand-in for the keyboard, so text can still be tapped and highlighted with the panel open.
            view.inputView = isFormatting ? UIView() : nil
            view.reloadInputViews()
        }
    }
    @ObservationIgnored fileprivate var changed: (RichText) -> Void = { _ in }
    @ObservationIgnored private weak var view: UITextView?
    /// What the next typed letters should look like. The text view forgets this when the keyboard goes.
    @ObservationIgnored private var nextLook: [NSAttributedString.Key: Any]?
    @ObservationIgnored private weak var panel: UITextFormattingViewController?

    /// How much bigger or smaller than usual text is, from the person's text size.
    static var scale: Double { UIFontMetrics(forTextStyle: .body).scaledValue(for: RichText.bodySize) / RichText.bodySize }
    /// Kept for the whole email. If the person changes their text size while writing, what is here already must not
    /// be read back as bigger or smaller than it is.
    @ObservationIgnored let scale = BodyEditor.scale
    static var plain: [NSAttributedString.Key: Any] { [.font: font(RichText.Style(), scale: scale), .foregroundColor: UIColor.label, .paragraphStyle: NSParagraphStyle.default] }

    func attach(_ view: UITextView) { self.view = view }
    func focus() { view?.becomeFirstResponder() }
    func endEditing() { view?.resignFirstResponder() }

    // MARK: Text view

    func textViewDidBeginEditing(_ view: UITextView) {
        isFocused = true
        if let nextLook { view.typingAttributes = nextLook }
        nextLook = nil
    }
    func textViewDidEndEditing(_ view: UITextView) { isFocused = false }
    func textViewDidChange(_ view: UITextView) {
        view.setNeedsDisplay()
        changed(RichText(view.attributedText, scale: scale))
        showCursor()
    }
    func textViewDidChangeSelection(_ view: UITextView) { panel?.formattingDescriptor = descriptor }

    func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // Return on an empty list item ends the list, as it does everywhere else.
        guard text == "\n", range.length == 0, let style = view.typingAttributes[.paragraphStyle] as? NSParagraphStyle, !style.textLists.isEmpty else { return true }
        let line = (view.text as NSString).paragraphRange(for: range)
        guard (view.text as NSString).substring(with: line).trimmingCharacters(in: .newlines).isEmpty else { return true }
        restyle { RichText.paragraphStyle($0, list: .some(nil)) }
        return false
    }

    /// The page scrolls, not the text view, so it has to be told where the cursor is.
    private func showCursor() {
        guard let view, let end = view.selectedTextRange?.end else { return }
        var parent = view.superview
        while let next = parent, !(next is UIScrollView) { parent = next.superview }
        guard let scroll = parent as? UIScrollView else { return }
        DispatchQueue.main.async { scroll.scrollRectToVisible(view.convert(view.caretRect(for: end), to: scroll).insetBy(dx: 0, dy: -12), animated: false) }
    }

    // MARK: Pasting

    func textPasteConfigurationSupporting(_ view: any UITextPasteConfigurationSupporting, combineItemAttributedStrings items: [NSAttributedString], for range: UITextRange) -> NSAttributedString {
        let all = NSMutableAttributedString()
        for item in items { all.append(item) }
        return Self.sendable(all)
    }

    /// Shows what will really be sent: no pictures within the text, and a link's address beside its words.
    static func sendable(_ pasted: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString()
        pasted.enumerateAttributes(in: NSRange(location: 0, length: pasted.length)) { look, range, _ in
            if look[.attachment] != nil { return }
            let part = NSMutableAttributedString(attributedString: pasted.attributedSubstring(from: range))
            if let link = (look[.link] as? URL)?.absoluteString ?? look[.link] as? String {
                part.removeAttribute(.link, range: NSRange(location: 0, length: part.length))
                let address = link.hasPrefix("mailto:") ? String(link.dropFirst(7)) : link, words = part.string.trimmingCharacters(in: .whitespacesAndNewlines)
                // Links are often shown without their beginning or last slash.
                if !words.isEmpty, !address.trimmingCharacters(in: ["/"]).hasSuffix(words.trimmingCharacters(in: ["/"])) {
                    var plain = look
                    plain[.link] = nil
                    part.append(NSAttributedString(string: " (\(address))", attributes: plain))
                }
            }
            result.append(part)
        }
        return result
    }

    // MARK: Format panel

    func showFormat() {
        guard let view, panel == nil, var top = view.window?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        nextLook = view.typingAttributes
        let size = UITextFormattingViewController.ComponentSize.self
        let configuration = UITextFormattingViewController.Configuration(groups: [
            .group([.component(.formattingStyles, size.automatic)]),
            .group([.component(.fontAttributes, size.regular), .component(.textColor, size.mini)]),
            .group([.component(.fontPicker, size.regular), .component(.fontPointSize, size.regular), .component(.listStyles, size.mini)]),
            .group([.component(.textAlignmentAndJustification, size.regular), .component(.textIndentation, size.regular)]),
        ])
        configuration.formattingStyles = Heading.allCases.map { .init(styleKey: $0.rawValue, title: $0.title, attributes: [.font: Self.font($0.style, scale: scale)]) }
        let panel = UITextFormattingViewController(configuration: configuration)
        panel.delegate = self
        panel.formattingDescriptor = descriptor
        self.panel = panel
        // The email stays bright, so changes can be seen as they are made.
        panel.modalPresentationStyle = .pageSheet
        if let sheet = panel.sheetPresentationController {
            let low = UISheetPresentationController.Detent.custom(identifier: .init("format")) { [weak panel] context in
                let wanted = panel?.preferredContentSize.height ?? 0
                return min(context.maximumDetentValue, wanted > 0 ? wanted : 345)
            }
            sheet.detents = [low]
            sheet.largestUndimmedDetentIdentifier = low.identifier
        }
        isFormatting = true
        view.becomeFirstResponder()
        // From here the text view remembers, unless it couldn't take the cursor.
        if view.isFirstResponder { nextLook = nil }
        panel.presentationController?.delegate = self
        top.present(panel, animated: true)
    }

    private enum Heading: String, CaseIterable {
        case title, subtitle, body, caption
        var title: LocalizedStringResource { switch self { case .title: "Title"; case .subtitle: "Subtitle"; case .body: "Body"; case .caption: "Caption" } }
        var style: RichText.Style { switch self { case .title: .init(isBold: true, size: 28); case .subtitle: .init(isBold: true, size: 22); case .body: .init(); case .caption: .init(size: 13) } }
    }

    private var descriptor: UITextFormattingViewController.FormattingDescriptor? {
        guard let view else { return nil }
        var found = view.selectedRange.length > 0 ? UITextFormattingViewController.FormattingDescriptor(string: view.attributedText, range: view.selectedRange)
            : .init(attributes: nextLook ?? view.typingAttributes)
        if let font = found.fonts.first { found.formattingStyleKey = Heading.allCases.first { Self.font($0.style, scale: scale).pointSize == font.pointSize }?.rawValue }
        return found
    }

    func textFormattingViewController(_ panel: UITextFormattingViewController, didChangeValue value: UITextFormattingViewController.ChangeValue) {
        switch value {
        case .bold(let isOn): setTrait(.traitBold, isOn)
        case .italic(let isOn): setTrait(.traitItalic, isOn)
        case .underline(let isOn): recolour { $0[.underlineStyle] = isOn ? NSUnderlineStyle.single.rawValue : nil }
        case .strikethrough(let isOn): recolour { $0[.strikethroughStyle] = isOn ? NSUnderlineStyle.single.rawValue : nil }
        case .font(let font): refont { old in UIFont(descriptor: font.fontDescriptor.withSymbolicTraits(old.fontDescriptor.symbolicTraits.intersection([.traitBold, .traitItalic])) ?? font.fontDescriptor, size: old.pointSize) }
        case .fontSize(let size): refont { $0.withSize(min(96, max(6, size))) }
        case .increaseFontSize: refont { $0.withSize(min(96, $0.pointSize + 1)) }
        case .decreaseFontSize: refont { $0.withSize(max(6, $0.pointSize - 1)) }
        case .textColor(let color): recolour { $0[.foregroundColor] = color }
        case .textList(let list): restyle { style in RichText.paragraphStyle(style, list: .some(list.flatMap { [.disc: RichText.List.disc, .hyphen: .hyphen, .decimal: .decimal][$0] ?? .disc })) }
        case .textAlignment(let alignment): restyle { $0.alignment = [.left: .left, .center: .center, .right: .right, .justified: .justified][alignment] ?? .natural }
        case .increaseIndentation: restyle { RichText.paragraphStyle($0, indentBy: 1) }
        case .decreaseIndentation: restyle { RichText.paragraphStyle($0, indentBy: -1) }
        case .formattingStyle(let key):
            guard let heading = Heading(rawValue: key), let view else { return }
            // A heading is a whole line.
            change(in: (view.text as NSString).paragraphRange(for: view.selectedRange)) { $0[.font] = Self.font(heading.style, scale: scale) }
        default: break
        }
        panel.formattingDescriptor = descriptor
    }

    func textFormattingDidFinish(_ panel: UITextFormattingViewController) {
        isFormatting = false
        panel.dismiss(animated: true) { [weak self] in self?.focus() }
    }

    /// Swiped away, rather than closed.
    func presentationControllerWillDismiss(_ controller: UIPresentationController) {
        controller.presentedViewController.transitionCoordinator?.notifyWhenInteractionChanges { [weak self] context in if !context.isCancelled { self?.isFormatting = false } }
    }
    func presentationControllerDidDismiss(_ controller: UIPresentationController) {
        isFormatting = false
        focus()
    }

    private func setTrait(_ trait: UIFontDescriptor.SymbolicTraits, _ isOn: Bool) {
        refont { font in
            let traits = font.fontDescriptor.symbolicTraits
            return font.fontDescriptor.withSymbolicTraits(isOn ? traits.union(trait) : traits.subtracting(trait)).map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
        }
    }
    private func refont(_ work: (UIFont) -> UIFont) { recolour { $0[.font] = work($0[.font] as? UIFont ?? Self.font(RichText.Style(), scale: scale)) } }
    private func recolour(_ work: (inout [NSAttributedString.Key: Any]) -> Void) { if let view { change(in: view.selectedRange, work) } }
    private func restyle(_ work: (NSMutableParagraphStyle) -> Void) {
        guard let view else { return }
        change(in: (view.text as NSString).paragraphRange(for: view.selectedRange)) {
            let style = (($0[.paragraphStyle] as? NSParagraphStyle) ?? .default).mutableCopy() as! NSMutableParagraphStyle
            work(style)
            $0[.paragraphStyle] = style
        }
    }

    /// Changes how some text looks, and what is typed next, as one step that shaking to undo reverses.
    private func change(in range: NSRange, _ work: (inout [NSAttributedString.Key: Any]) -> Void) {
        guard let view else { return }
        let before = view.attributedText!, selection = view.selectedRange
        if range.length > 0 {
            let text = NSMutableAttributedString(attributedString: before)
            before.enumerateAttributes(in: range) { old, part, _ in
                var new = old
                work(&new)
                text.setAttributes(new, range: part)
            }
            set(text, selection)
        }
        var next = nextLook ?? view.typingAttributes
        work(&next)
        view.typingAttributes = next
        nextLook = view.isFirstResponder ? nil : next
        changed(RichText(view.attributedText, scale: scale))
    }

    private func set(_ text: NSAttributedString, _ selection: NSRange) {
        guard let view else { return }
        let old = view.attributedText!, oldSelection = view.selectedRange
        view.undoManager?.registerUndo(withTarget: self) { editor in
            MainActor.assumeIsolated {
                editor.set(old, oldSelection)
                if let view = editor.view { editor.changed(RichText(view.attributedText, scale: editor.scale)) }
            }
        }
        view.attributedText = text
        view.selectedRange = selection
        view.invalidateIntrinsicContentSize()
    }

    fileprivate static func font(_ style: RichText.Style, scale: Double) -> UIFont {
        let size = style.size * scale
        let base = style.font.map { UIFontDescriptor(fontAttributes: [.family: $0]) } ?? UIFont.systemFont(ofSize: size).fontDescriptor
        let traits: UIFontDescriptor.SymbolicTraits = [style.isBold ? .traitBold : [], style.isItalic ? .traitItalic : []]
        return UIFont(descriptor: traits.isEmpty ? base : base.withSymbolicTraits(traits) ?? base, size: size)
    }
}

/// Where an email is written.
struct BodyField: UIViewRepresentable {
    let editor: BodyEditor
    let start: RichText
    let prompt: String
    /// Writing starts above what is there already, such as a signature, not after it.
    var startsAtTop = false
    let changed: (RichText) -> Void

    func makeUIView(context: Context) -> BodyView {
        let view = BodyView()
        view.delegate = editor
        view.pasteDelegate = editor
        view.isScrollEnabled = false
        view.allowsEditingTextAttributes = true
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.attributedText = start.attributed(scale: editor.scale)
        if startsAtTop { view.selectedRange = NSRange(location: 0, length: 0) }
        view.typingAttributes = view.attributedText.length > 0 ? view.typingAttributes : BodyEditor.plain
        view.prompt.text = prompt
        view.accessibilityLabel = prompt
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        editor.attach(view)
        return view
    }

    func updateUIView(_ view: BodyView, context: Context) { editor.changed = changed }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: BodyView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: ceil(view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }
}

/// Shows a prompt until something is written.
final class BodyView: UITextView {
    let prompt = UILabel()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        prompt.font = .preferredFont(forTextStyle: .body)
        prompt.adjustsFontForContentSizeCategory = true
        prompt.textColor = UIColor(Color.nightjarGrey)
        prompt.isAccessibilityElement = false
        addSubview(prompt)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isList = !((typingAttributes[.paragraphStyle] as? NSParagraphStyle)?.textLists ?? []).isEmpty
        prompt.isHidden = textStorage.length > 0 || isList
        prompt.frame = CGRect(origin: .zero, size: prompt.sizeThatFits(bounds.size))
    }
}

// MARK: Between the model and the screen

extension RichText {
    private static let step: CGFloat = 28

    static func paragraphStyle(_ style: NSMutableParagraphStyle, list: List?? = nil, indentBy change: Int = 0) {
        let old = self.list(style), indent = min(deepestIndent, max(0, self.indent(style) + change)), new = list ?? old
        style.textLists = new.map { [NSTextList(markerFormat: [.disc: .disc, .hyphen: .hyphen, .decimal: .decimal][$0]!, options: 0)] } ?? []
        style.firstLineHeadIndent = CGFloat(indent) * step + (new == nil ? 0 : 4)
        style.headIndent = CGFloat(indent) * step + (new == nil ? 0 : step)
        style.tabStops = new == nil ? NSParagraphStyle.default.tabStops : [NSTextTab(textAlignment: .natural, location: style.headIndent)]
    }
    private static func indent(_ style: NSParagraphStyle) -> Int { max(0, Int(((style.headIndent - (style.textLists.isEmpty ? 0 : step)) / step).rounded())) }
    private static func list(_ style: NSParagraphStyle) -> List? { style.textLists.last.map { [.disc: List.disc, .hyphen: .hyphen, .decimal: .decimal][$0.markerFormat] ?? .disc } }

    @MainActor init(_ text: NSAttributedString, scale: Double) {
        let string = text.string as NSString
        var paragraphs: [Paragraph] = [], start = 0
        repeat {
            var end = 0, next = 0
            string.getParagraphStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
            var paragraph = Paragraph()
            let style = start < string.length ? text.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle : nil
            if let style {
                paragraph.list = Self.list(style)
                paragraph.indent = Self.indent(style)
                paragraph.alignment = [.left: .left, .center: .center, .right: .right, .justified: .justify][style.alignment] ?? .natural
            }
            text.enumerateAttributes(in: NSRange(location: start, length: end - start)) { look, range, _ in
                let words = string.substring(with: range).replacing("\u{fffc}", with: ""), style = Self.style(look, scale)
                if words.isEmpty { return }
                if paragraph.runs.last?.style == style { paragraph.runs[paragraph.runs.count - 1].text += words } else { paragraph.runs.append(Run(text: words, style: style)) }
            }
            paragraphs.append(paragraph)
            if next == start || next == end { break }
            start = next
        } while true
        self.paragraphs = paragraphs
    }

    @MainActor private static func style(_ look: [NSAttributedString.Key: Any], _ scale: Double) -> Style {
        let font = look[.font] as? UIFont ?? .preferredFont(forTextStyle: .body), traits = font.fontDescriptor.symbolicTraits
        var style = Style(isBold: traits.contains(.traitBold), isItalic: traits.contains(.traitItalic), isUnderlined: (look[.underlineStyle] as? Int ?? 0) != 0, isStruck: (look[.strikethroughStyle] as? Int ?? 0) != 0)
        style.size = (font.pointSize / scale * 2).rounded() / 2
        style.font = font.familyName.hasPrefix(".") ? nil : font.familyName
        if let color = look[.foregroundColor] as? UIColor, color != .label {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
            style.color = byte(red) << 16 | byte(green) << 8 | byte(blue)
        }
        return style
    }

    @MainActor func attributed(scale: Double) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, paragraph) in paragraphs.enumerated() {
            let style = NSMutableParagraphStyle()
            style.alignment = [.left: .left, .center: .center, .right: .right, .justify: .justified][paragraph.alignment] ?? .natural
            Self.paragraphStyle(style, list: .some(paragraph.list), indentBy: paragraph.indent)
            let runs = index < paragraphs.count - 1 ? paragraph.runs + [Run(text: "\n", style: paragraph.runs.last?.style ?? Style())] : paragraph.runs
            for run in runs {
                var look: [NSAttributedString.Key: Any] = [.font: BodyEditor.font(run.style, scale: scale), .paragraphStyle: style, .foregroundColor: run.style.color.map { UIColor(red: CGFloat($0 >> 16) / 255, green: CGFloat($0 >> 8 & 255) / 255, blue: CGFloat($0 & 255) / 255, alpha: 1) } ?? UIColor.label]
                if run.style.isUnderlined { look[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                if run.style.isStruck { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                result.append(NSAttributedString(string: run.text, attributes: look))
            }
        }
        return result
    }
}
