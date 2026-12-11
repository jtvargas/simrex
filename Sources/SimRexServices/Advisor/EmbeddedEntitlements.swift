import Foundation

enum EmbeddedEntitlements {
    static let segment = "__TEXT"
    static let section = "__entitlements"

    static func data(executable path: String) -> Data? {
        guard let file = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return nil }
        return data(in: file)
    }

    static func data(in file: Data) -> Data? {
        let image = Image(bytes: file)
        for slice in image.slices() {
            if let found = image.entitlements(in: slice) { return found }
        }
        return nil
    }

    private struct Image {
        static let thin: UInt32 = 0xFEED_FACF
        static let fat: UInt32 = 0xCAFE_BABE
        static let fatWide: UInt32 = 0xCAFE_BABF
        static let segmentCommand: UInt32 = 0x19
        static let headerSize = 32
        static let segmentSize = 72
        static let sectionSize = 80
        static let nameSize = 16
        static let mostSlices = 32
        static let mostCommands = 4096

        let bytes: Data

        func slices() -> [Range<Int>] {
            guard let magic = word(0, bigEndian: true) else { return [] }
            guard magic == Self.fat || magic == Self.fatWide else { return [0..<bytes.count] }
            guard let count = word(4, bigEndian: true), count <= Self.mostSlices else { return [] }
            let wide = magic == Self.fatWide
            return (0..<Int(count)).compactMap { index -> Range<Int>? in
                let entry = 8 + index * (wide ? 32 : 20)
                let offset = wide ? long(entry + 8, bigEndian: true) : word(entry + 8, bigEndian: true).map(UInt64.init)
                let size = wide ? long(entry + 16, bigEndian: true) : word(entry + 12, bigEndian: true).map(UInt64.init)
                guard let offset, let size else { return nil }
                return range(at: offset, count: size)
            }
        }

        func entitlements(in slice: Range<Int>) -> Data? {
            let base = slice.lowerBound
            guard word(base) == Self.thin, let commands = word(base + 16), commands <= Self.mostCommands else { return nil }
            var cursor = base + Self.headerSize
            for _ in 0..<commands {
                guard let command = word(cursor), let size = word(cursor + 4), size >= 8 else { return nil }
                if command == Self.segmentCommand, name(cursor + 8) == EmbeddedEntitlements.segment, let sections = word(cursor + 64) {
                    for index in 0..<min(Int(sections), Self.mostCommands) {
                        let header = cursor + Self.segmentSize + index * Self.sectionSize
                        guard name(header) == EmbeddedEntitlements.section else { continue }
                        guard let length = long(header + 40), let offset = word(header + 48),
                              let found = range(at: UInt64(base) + UInt64(offset), count: length), found.upperBound <= slice.upperBound
                        else { return nil }
                        return bytes.subdata(in: bytes.startIndex + found.lowerBound..<bytes.startIndex + found.upperBound)
                    }
                }
                cursor += Int(size)
            }
            return nil
        }

        private func range(at offset: UInt64, count: UInt64) -> Range<Int>? {
            let (end, overflow) = offset.addingReportingOverflow(count)
            guard !overflow, end <= UInt64(bytes.count) else { return nil }
            return Int(offset)..<Int(end)
        }

        private func word(_ offset: Int, bigEndian: Bool = false) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
            return bigEndian ? UInt32(bigEndian: value) : UInt32(littleEndian: value)
        }

        private func long(_ offset: Int, bigEndian: Bool = false) -> UInt64? {
            guard offset >= 0, offset + 8 <= bytes.count else { return nil }
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self) }
            return bigEndian ? UInt64(bigEndian: value) : UInt64(littleEndian: value)
        }

        private func name(_ offset: Int) -> String? {
            guard offset >= 0, offset + Self.nameSize <= bytes.count else { return nil }
            let start = bytes.startIndex + offset
            return String(decoding: bytes[start..<start + Self.nameSize].prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
