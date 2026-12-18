import Foundation

/// Just enough Mach-O parsing to list architectures, linked dylibs, and rpaths.
/// Reads headers only, so it's fast even on 300 MB frameworks.
struct MachOFile {
    var architectures: [String]
    /// The slice the load commands were read from.
    var slice: String?
    var dylibs: [(installName: String, link: LinkKind)]
    var rpaths: [String]

    enum LinkKind: String, Codable, Sendable { case normal, weak, reexport, lazy, upward }

    private static let fatMagic: UInt32 = 0xcafe_babe
    private static let fatMagic64: UInt32 = 0xcafe_babf
    private static let magic64: UInt32 = 0xfeed_facf
    private static let magic32: UInt32 = 0xfeed_face

    /// `preferredArch` picks the slice of a universal binary (the one the process runs).
    static func read(path: String, preferredArch: String? = nil) -> MachOFile? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        func bytes(at offset: UInt64, count: Int) -> [UInt8]? {
            guard (try? fh.seek(toOffset: offset)) != nil,
                  let data = try? fh.read(upToCount: count), data.count == count else { return nil }
            return [UInt8](data)
        }

        guard let head = bytes(at: 0, count: 8) else { return nil }
        let magicBE = head.u32BE(0)
        guard magicBE == fatMagic || magicBE == fatMagic64 else {
            return thin(at: 0, read: bytes).map { MachOFile(architectures: [$0.arch], slice: $0.arch, dylibs: $0.dylibs, rpaths: $0.rpaths) }
        }

        // Universal binary. 0xcafebabe is also a Java class file, which has a huge "count".
        let count = Int(head.u32BE(4))
        guard count > 0, count < 32 else { return nil }
        let is64 = magicBE == fatMagic64
        let entrySize = is64 ? 32 : 20
        guard let table = bytes(at: 8, count: count * entrySize) else { return nil }

        let slices: [(arch: String, offset: UInt64)] = (0..<count).map { i in
            let e = i * entrySize
            let arch = archName(cpu: table.u32BE(e), sub: table.u32BE(e + 4))
            let offset = is64 ? table.u64BE(e + 8) : UInt64(table.u32BE(e + 8))
            return (arch, offset)
        }
        let order = [preferredArch].compactMap { $0 } + hostArchPreference
        let chosen = order.lazy.compactMap { want in slices.first { $0.arch == want } }.first ?? slices[0]
        let parsed = thin(at: chosen.offset, read: bytes)
        return MachOFile(architectures: slices.map(\.arch), slice: chosen.arch,
                         dylibs: parsed?.dylibs ?? [], rpaths: parsed?.rpaths ?? [])
    }

    private static var hostArchPreference: [String] {
        #if arch(arm64)
        return ["arm64e", "arm64", "x86_64"]
        #else
        return ["x86_64", "x86_64h"]
        #endif
    }

    private static func thin(at offset: UInt64, read: (UInt64, Int) -> [UInt8]?)
        -> (arch: String, dylibs: [(installName: String, link: LinkKind)], rpaths: [String])? {
        guard let h = read(offset, 32) else { return nil }
        let magic = h.u32LE(0)
        guard magic == magic64 || magic == magic32 else { return nil }
        let arch = archName(cpu: h.u32LE(4), sub: h.u32LE(8))
        let ncmds = Int(h.u32LE(16))
        let sizeofcmds = Int(h.u32LE(20))
        let headerSize: UInt64 = magic == magic64 ? 32 : 28
        guard sizeofcmds > 0, sizeofcmds < 16 << 20,
              let cmds = read(offset + headerSize, sizeofcmds) else { return (arch, [], []) }

        var dylibs: [(String, LinkKind)] = []
        var rpaths: [String] = []
        var pos = 0
        for _ in 0..<ncmds {
            guard pos + 8 <= cmds.count else { break }
            let cmd = cmds.u32LE(pos)
            let size = Int(cmds.u32LE(pos + 4))
            guard size >= 8, pos + size <= cmds.count else { break }
            let link: LinkKind?
            switch cmd {
            case 0xc: link = .normal               // LC_LOAD_DYLIB
            case 0x8000_0018: link = .weak         // LC_LOAD_WEAK_DYLIB
            case 0x8000_001f: link = .reexport     // LC_REEXPORT_DYLIB
            case 0x20: link = .lazy                // LC_LAZY_LOAD_DYLIB
            case 0x8000_0023: link = .upward       // LC_LOAD_UPWARD_DYLIB
            default: link = nil
            }
            if let link, let name = cmds.lcString(command: pos, size: size) {
                dylibs.append((name, link))
            } else if cmd == 0x8000_001c, let path = cmds.lcString(command: pos, size: size) { // LC_RPATH
                rpaths.append(path)
            }
            pos += size
        }
        return (arch, dylibs, rpaths)
    }

    static func archName(cpu: UInt32, sub: UInt32) -> String {
        switch cpu {
        case 0x0100_000c: return sub & 0xff == 2 ? "arm64e" : "arm64"
        case 0x0100_0007: return sub & 0xff == 8 ? "x86_64h" : "x86_64"
        case 7: return "i386"
        case 12: return "arm"
        default: return String(format: "cpu(0x%x)", cpu)
        }
    }
}

private extension Array where Element == UInt8 {
    func u32LE(_ i: Int) -> UInt32 {
        UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }
    func u32BE(_ i: Int) -> UInt32 {
        UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16 | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3])
    }
    func u64BE(_ i: Int) -> UInt64 { UInt64(u32BE(i)) << 32 | UInt64(u32BE(i + 4)) }

    /// The `lc_str` at offset 8 of dylib/rpath commands: an offset from the command start.
    func lcString(command pos: Int, size: Int) -> String? {
        guard size >= 12 else { return nil }
        let start = pos + Int(u32LE(pos + 8))
        let end = pos + size
        guard start < end else { return nil }
        let bytes = self[start..<end].prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}
