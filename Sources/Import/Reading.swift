import Compression
import Foundation

// Files from other apps are strangers. Every read here is checked: a wrong number gives zero or an error, never a crash.

enum ImportProblem: LocalizedError {
    case unknown, damaged, empty, tooBig
    var errorDescription: String? {
        switch self {
        case .unknown: "This is not a file Milo can import. Choose a Maki Motion project, an Alight Motion project or XML, or an After Effects .aep, .aepx or .ffx file."
        case .damaged: "This file is damaged or was saved in a way Milo cannot read."
        case .empty: "There is nothing in this file that Milo can use."
        case .tooBig: "This file is too big to import."
        }
    }
}

/// A window onto a file. Numbers are big-endian unless the name says otherwise.
struct Bytes {
    private let data: Data
    private let from: Int
    let count: Int

    init(_ data: Data) { self.init(data, data.startIndex, data.count) }
    private init(_ data: Data, _ from: Int, _ count: Int) { self.data = data; self.from = from; self.count = count }

    subscript(_ i: Int) -> Int { i >= 0 && i < count ? Int(data[from + i]) : 0 }
    func slice(_ at: Int, _ n: Int) -> Bytes {
        let a = min(max(at, 0), count)
        return Bytes(data, from + a, min(max(n, 0), count - a))
    }
    func u16(_ i: Int) -> Int { self[i] << 8 | self[i + 1] }
    func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i + 2) }
    func s32(_ i: Int) -> Int { Int(Int32(truncatingIfNeeded: u32(i))) }
    func le16(_ i: Int) -> Int { self[i] | self[i + 1] << 8 }
    func le32(_ i: Int) -> Int { le16(i) | le16(i + 2) << 16 }
    func f32(_ i: Int) -> Double { clean(Double(Float(bitPattern: UInt32(truncatingIfNeeded: u32(i))))) }
    func f64(_ i: Int) -> Double { clean(Double(bitPattern: UInt64(u32(i)) << 32 | UInt64(u32(i + 4)))) }
    private func clean(_ v: Double) -> Double { v.isFinite && abs(v) < 1e12 ? v : 0 }
    /// Text up to the first zero byte.
    func text(_ at: Int = 0, _ n: Int = .max) -> String { String(decoding: slice(at, n).raw.prefix { $0 != 0 }, as: UTF8.self) }
    var raw: Data { data.subdata(in: from..<from + count) }
}

/// The zip files Alight Motion shares: entries that are stored or deflated.
struct Zip {
    struct Entry { var name: String; var method, packed, size, offset: Int }
    private let file: Bytes
    let entries: [Entry]

    init(_ data: Data) throws {
        file = Bytes(data)
        // The list of contents is found from the end, behind a comment of at most 64 KB.
        var end = file.count - 22
        let stop = max(end - 65_535, 0)
        while end >= stop, file.le32(end) != 0x0605_4b50 { end -= 1 }
        guard end >= stop, end >= 0 else { throw ImportProblem.damaged }
        var at = file.le32(end + 16), found: [Entry] = []
        for _ in 0..<file.le16(end + 10) {
            guard file.le32(at) == 0x0201_4b50 else { throw ImportProblem.damaged }
            let n = file.le16(at + 28)
            found.append(Entry(name: file.slice(at + 46, n).text(), method: file.le16(at + 10), packed: file.le32(at + 20), size: file.le32(at + 24), offset: file.le32(at + 42)))
            at += 46 + n + file.le16(at + 30) + file.le16(at + 32)
        }
        entries = found
    }

    /// Unpacks one entry piece by piece. It may never grow past the size it announced.
    private func unpack(_ e: Entry, _ put: @escaping (Data) throws -> Void) throws {
        let start = e.offset + 30 + file.le16(e.offset + 26) + file.le16(e.offset + 28)
        guard file.le32(e.offset) == 0x0403_4b50, start + e.packed <= file.count else { throw ImportProblem.damaged }
        let body = file.slice(start, e.packed)
        var made = 0
        func take(_ d: Data) throws {
            made += d.count
            guard made <= e.size else { throw ImportProblem.damaged }
            try put(d)
        }
        let step = 1 << 20
        switch e.method {
        case 0: for i in stride(from: 0, to: body.count, by: step) { try take(body.slice(i, step).raw) }
        case 8:
            let filter = try OutputFilter(.decompress, using: .zlib) { if let d = $0 { try take(d) } }
            for i in stride(from: 0, to: body.count, by: step) { try filter.write(body.slice(i, step).raw) }
            try filter.finalize()
        default: throw ImportProblem.damaged
        }
        guard made == e.size else { throw ImportProblem.damaged }
    }

    func data(_ e: Entry, limit: Int) throws -> Data {
        guard e.size <= limit else { throw ImportProblem.tooBig }
        var out = Data()
        try unpack(e) { out.append($0) }
        return out
    }

    func save(_ e: Entry, to url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try unpack(e) { try handle.write(contentsOf: $0) }
    }
}

/// An XML file as a tree.
final class Node {
    let name: String
    let attributes: [String: String]
    fileprivate(set) var children: [Node] = []
    fileprivate(set) var text = ""

    init(_ name: String, _ attributes: [String: String] = [:]) { self.name = name; self.attributes = attributes }

    subscript(_ key: String) -> String? { attributes[key] }
    func number(_ key: String) -> Double? { attributes[key].flatMap { Node.real($0) } }
    func first(_ name: String) -> Node? { children.first { $0.name == name } }
    func all(_ name: String) -> [Node] { children.filter { $0.name == name } }

    static func real(_ s: some StringProtocol) -> Double? {
        guard let v = Double(s.trimmingCharacters(in: .whitespaces)), v.isFinite, abs(v) < 1e12 else { return nil }
        return v
    }

    static func read(_ data: Data) throws -> Node {
        let reader = Reader(), parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), let root = reader.root else { throw ImportProblem.damaged }
        return root
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var root: Node?
        private var open: [Node] = []
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            let n = Node(name, attributes)
            if let top = open.last { top.children.append(n) } else if root == nil { root = n }
            open.append(n)
            if open.count > 400 { parser.abortParsing() }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { open.last?.text += string }
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) { _ = open.popLast() }
    }
}
