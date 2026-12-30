import Foundation

/// Writes a ZIP whose file names every system reads the same way.
///
/// Names are stored composed (NFC) and marked as UTF-8, so Korean names survive on Windows and Linux;
/// the archives macOS tools make leave that mark out. Files are stored without compression.
public enum ZipArchive {
    public static func data(for files: [(name: String, contents: Data)], modified: Date = Date()) -> Data {
        var archive = Data()
        var directory = Data()
        let stamp = dosStamp(modified)

        for file in files {
            let name = Data(file.name.precomposedStringWithCanonicalMapping.utf8)
            let checksum = crc32(file.contents)
            let size = UInt32(file.contents.count)
            let offset = UInt32(archive.count)

            var shared = Data()
            shared.append(UInt16(20))            // version needed
            shared.append(UInt16(0x0800))        // names are UTF-8
            shared.append(UInt16(0))             // stored
            shared.append(stamp.time)
            shared.append(stamp.date)
            shared.append(checksum)
            shared.append(size)
            shared.append(size)
            shared.append(UInt16(name.count))
            shared.append(UInt16(0))             // extra field length

            archive.append(UInt32(0x0403_4b50))
            archive.append(shared)
            archive.append(name)
            archive.append(file.contents)

            directory.append(UInt32(0x0201_4b50))
            directory.append(UInt16(20))         // version made by
            directory.append(shared)
            directory.append(UInt16(0))          // comment length
            directory.append(UInt16(0))          // disk number
            directory.append(UInt16(0))          // internal attributes
            directory.append(UInt32(0))          // external attributes
            directory.append(offset)
            directory.append(name)
        }

        let start = UInt32(archive.count)
        archive.append(directory)
        archive.append(UInt32(0x0605_4b50))
        archive.append(UInt16(0))
        archive.append(UInt16(0))
        archive.append(UInt16(files.count))
        archive.append(UInt16(files.count))
        archive.append(UInt32(directory.count))
        archive.append(start)
        archive.append(UInt16(0))
        return archive
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xff)] ^ (crc >> 8)
        }
        return crc ^ 0xffff_ffff
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in
            value & 1 == 1 ? 0xedb8_8320 ^ (value >> 1) : value >> 1
        }
    }

    private static func dosStamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(0, (parts.year ?? 1980) - 1980)
        let time = UInt16((parts.hour ?? 0) << 11 | (parts.minute ?? 0) << 5 | (parts.second ?? 0) / 2)
        let day = UInt16(year << 9 | (parts.month ?? 1) << 5 | (parts.day ?? 1))
        return (time, day)
    }
}

private extension Data {
    mutating func append(_ value: UInt16) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func append(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
