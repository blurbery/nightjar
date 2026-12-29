import Foundation
import Synchronization

/// Takes Gmail's answer about a file as it arrives, and decodes it on the way. The usual way would hold a 25 MB file in
/// memory several times over: once as Gmail sent it, then as text, then as the file itself.
struct FileDecoder {
    private enum Place { case before, inside, after }
    private var place = Place.before
    /// Whatever came before the file's own data, and after it.
    private var head = Data(), tail = Data()
    /// The last thing in the answer that isn't a space, however long its ending is.
    private var last: UInt8?
    /// How big the email says the file is, and how big this answer does. It has to be at least that.
    private let expected: Int
    private var size: Int?
    private var bits: UInt32 = 0, waiting = 0, padding: [UInt8] = []
    private(set) var file = Data()

    init(size: Int = 0) {
        expected = max(size, 0)
        file.reserveCapacity(min(expected, 50_000_000))
    }

    mutating func take(_ new: Data) throws(MailError) {
        switch place {
        case .before:
            head += new
            guard let start = Self.start(in: head) else {
                // The data comes almost at once, so this isn't an answer about a file.
                if head.count > 100_000 { throw .badResponse }
                return
            }
            place = .inside
            let rest = head[start...]
            size = Self.size(in: head[..<start])
            head = Data()
            try decode(rest)
        case .inside: try decode(new)
        case .after: end(with: new)
        }
    }

    private mutating func end(with new: Data) {
        // A very long ending isn't kept.
        if tail.count < 10_000 { tail += new }
        last = new.last { ![0x20, 0x09, 0x0A, 0x0D].contains($0) } ?? last
    }

    private static func size(in text: Data) -> Int? { String(decoding: text, as: UTF8.self).firstMatch(of: /"size"\s*:\s*(\d+)/).flatMap { Int($0.1) } }

    /// The whole file. Throws if any of it is missing.
    func finished() throws(MailError) -> Data {
        struct Empty: Decodable { let size: Int? }
        switch place {
        case .after:
            // Well formed, but with part of the file missing.
            if file.count < max(expected, size ?? Self.size(in: tail) ?? 0) { throw .badResponse }
            // Cut off after the file, so it may not be the answer Gmail meant to give.
            guard last == UInt8(ascii: "}") else { throw .badResponse }
            return file
        case .before where expected == 0 && (try? JSONDecoder().decode(Empty.self, from: head))?.size == 0: return Data()
        default: throw .badResponse
        }
    }

    /// Just inside the quotes after `"data":`.
    private static func start(in head: Data) -> Data.Index? {
        var from = head.startIndex
        while let key = head.range(of: Data("\"data\"".utf8), in: from..<head.endIndex) {
            let rest = head[key.upperBound...].drop { [0x20, 0x09, 0x0A, 0x0D].contains($0) }
            if rest.isEmpty { return nil }
            if rest.first == UInt8(ascii: ":") {
                let value = rest.dropFirst().drop { [0x20, 0x09, 0x0A, 0x0D].contains($0) }
                return value.first == UInt8(ascii: "\"") ? value.index(after: value.startIndex) : nil
            }
            from = key.upperBound
        }
        return nil
    }

    private mutating func decode(_ text: Data) throws(MailError) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.count * 3 / 4 + 3)
        for index in text.indices {
            let character = text[index], value: UInt8
            switch character {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"): value = character - 65
            case UInt8(ascii: "a")...UInt8(ascii: "z"): value = character - 71
            case UInt8(ascii: "0")...UInt8(ascii: "9"): value = character + 4
            case UInt8(ascii: "-"), UInt8(ascii: "+"): value = 62
            case UInt8(ascii: "_"), UInt8(ascii: "/"): value = 63
            case UInt8(ascii: "\""):
                place = .after
                file.append(contentsOf: bytes)
                end(with: text[text.index(after: index)...])
                // One letter left over is only six bits, so something was lost.
                if waiting == 6 { throw .badResponse }
                let end = String(decoding: padding, as: UTF8.self).lowercased().replacing("\\u003d", with: "=")
                // Padding can be left out, but if it is there it has to fit what came before it.
                if !end.isEmpty, end != (waiting == 4 ? "==" : waiting == 2 ? "=" : "") { throw .badResponse }
                return
            // Padding, which can also be written "\u003d". Nothing else can follow it.
            case UInt8(ascii: "="), UInt8(ascii: "\\"): value = 0; if padding.isEmpty { padding.append(character); continue }
            default:
                throw .badResponse
            }
            if !padding.isEmpty {
                guard padding.count < 12 else { throw .badResponse }
                padding.append(character)
                continue
            }
            bits = bits << 6 | UInt32(value)
            waiting += 6
            if waiting >= 8 {
                waiting -= 8
                bytes.append(UInt8(truncatingIfNeeded: bits >> UInt32(waiting)))
            }
        }
        file.append(contentsOf: bytes)
    }
}

/// One request for a file, which reports how far it has got. An answer other than the file comes back as it is.
final class Download: NSObject, URLSessionDataDelegate {
    private struct State {
        var decoder: FileDecoder, other = Data(), told = 0.0
        var response: URLResponse?
        var problem: MailError?
        var isFile: Bool { (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false }
        var done: CheckedContinuation<(Data, URLResponse), any Error>?
    }
    private let state: Mutex<State>
    private let size: Int
    private let progress: @Sendable (Double) -> Void

    private init(size: Int, progress: @escaping @Sendable (Double) -> Void) {
        state = Mutex(State(decoder: FileDecoder(size: size)))
        self.size = size
        self.progress = progress
    }

    static func run(_ request: URLRequest, in session: URLSession, size: Int, progress: @escaping @Sendable (Double) -> Void) async throws -> (Data, URLResponse) {
        let task = session.dataTask(with: request), download = Download(size: size, progress: progress)
        task.delegate = download
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                download.state.withLock { $0.done = done }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        state.withLock { $0.response = response }
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let (news, isBroken) = state.withLock { state -> (Double?, Bool) in
            guard state.isFile else {
                if state.other.count < 100_000 { state.other += data }
                return (nil, false)
            }
            guard state.problem == nil else { return (nil, true) }
            do throws(MailError) { try state.decoder.take(data) } catch { state.problem = error; return (nil, true) }
            let part = size > 0 ? min(1, Double(state.decoder.file.count) / Double(size)) : 0
            guard part >= state.told + 0.01 else { return (nil, false) }
            state.told = part
            return (part, false)
        }
        if isBroken { dataTask.cancel() }
        if let news { progress(news) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (done, result) = state.withLock { state -> (CheckedContinuation<(Data, URLResponse), any Error>?, Result<(Data, URLResponse), any Error>) in
            let done = state.done
            state.done = nil
            if let problem = state.problem { return (done, .failure(problem)) }
            if let error { return (done, .failure(error)) }
            guard let response = state.response else { return (done, .failure(MailError.badResponse)) }
            guard state.isFile else { return (done, .success((state.other, response))) }
            return (done, Result { (try state.decoder.finished(), response) })
        }
        done?.resume(with: result)
    }
}
