import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Made-up files for the sample mailbox, drawn when they are first needed.
enum SampleFiles {
    /// By sender.
    static let all: [String: [(name: String, type: String, data: Data)]] = [
        "Tom Reyes": [("Ridge at sunrise.jpg", "image/jpeg", picture), ("Route notes.pdf", "application/pdf", document("The ridge route", ["Start at the car park by the bridge.", "Follow the stream for 3 km, then turn left at the wall.", "The last climb is steep. Allow four hours in all."]))],
        // Can only be saved, because it is a web page.
        "City Water": [("December bill.pdf", "application/pdf", document("Your December bill", ["Amount due: 42.10", "Collected automatically on 4 January."])), ("How we work it out.html", "text/html", Data("<h1>How we work it out</h1><p>Units used, times the price of each.</p>".utf8))],
    ]

    static func attachments(of sender: String) -> [MailAttachment] {
        (all[sender] ?? []).enumerated().map { MailAttachment(name: $1.name, size: $1.data.count, type: $1.type, position: $0, attachmentID: "sample") }
    }

    private static let picture: Data = {
        let width = 1200, height = 800, data = NSMutableData()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return Data() }
        for (index, color) in [(1.0, 0.80, 0.55), (0.98, 0.62, 0.48), (0.75, 0.45, 0.60)].enumerated() {
            context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            context.fill(CGRect(x: 0, y: 500 - index * 130, width: width, height: height))
        }
        context.setFillColor(red: 1, green: 0.95, blue: 0.80, alpha: 1)
        context.fillEllipse(in: CGRect(x: 760, y: 430, width: 150, height: 150))
        for (points, shade) in [([(0, 300), (300, 480), (560, 330), (850, 520), (1200, 340)], 0.38), ([(0, 180), (240, 260), (520, 170), (880, 310), (1200, 200)], 0.22)] {
            context.setFillColor(red: shade, green: shade * 0.9, blue: shade * 1.5, alpha: 1)
            context.addLines(between: [CGPoint(x: 0, y: 0)] + points.map { CGPoint(x: $0.0, y: $0.1) } + [CGPoint(x: width, y: 0)])
            context.fillPath()
        }
        guard let image = context.makeImage(), let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : Data()
    }()

    private static func document(_ title: String, _ lines: [String]) -> Data {
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { return Data() }
        context.beginPDFPage(nil)
        for (index, text) in ([title] + lines).enumerated() {
            let font = CTFontCreateUIFontForLanguage(index == 0 ? .emphasizedSystem : .system, index == 0 ? 26 : 15, nil) as Any
            context.textPosition = CGPoint(x: 60, y: 750 - Double(index) * 34)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), context)
        }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}
