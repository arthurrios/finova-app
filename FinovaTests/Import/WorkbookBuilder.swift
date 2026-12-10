//
//  WorkbookBuilder.swift
//  FinovaTests
//
//  Builds small fake workbooks in code, so a test can say exactly which cell is text and which is a
//  number. All data is made up.
//
//  * XLSX: a STORED (uncompressed) zip with the parts the reader needs.
//  * XLS: a BIFF8 stream (`biff`) and the same stream wrapped in a minimal OLE2 container (`xls`).
//

import Foundation

enum WorkbookCell {
    case text(String)
    case number(Double)
    /// An Excel serial under a date-formatted style.
    case date(Double)
    /// XLS only: a FORMULA whose cached result is text (followed by a STRING record).
    case formulaText(String)
    case empty
}

enum WorkbookBuilder {

    // MARK: - XLSX

    static func xlsx(sheets: [[[WorkbookCell]]], date1904: Bool = false) -> Data {
        var shared: [String] = []
        func sharedIndex(_ text: String) -> Int {
            if let index = shared.firstIndex(of: text) { return index }
            shared.append(text)
            return shared.count - 1
        }

        var sheetXMLs: [String] = []
        for rows in sheets {
            var xml = #"<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>"#
            for (r, row) in rows.enumerated() {
                xml += #"<row r="\#(r + 1)">"#
                for (c, cell) in row.enumerated() {
                    let ref = "\(columnLetters(c))\(r + 1)"
                    switch cell {
                    case .text(let text), .formulaText(let text):
                        xml += #"<c r="\#(ref)" t="s"><v>\#(sharedIndex(text))</v></c>"#
                    case .number(let value):
                        xml += #"<c r="\#(ref)"><v>\#(value)</v></c>"#
                    case .date(let serial):
                        xml += #"<c r="\#(ref)" s="1"><v>\#(serial)</v></c>"#
                    case .empty:
                        break
                    }
                }
                xml += "</row>"
            }
            xml += "</sheetData></worksheet>"
            sheetXMLs.append(xml)
        }

        var sst = #"<?xml version="1.0" encoding="UTF-8"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">"#
        for text in shared { sst += "<si><t>\(escape(text))</t></si>" }
        sst += "</sst>"

        let styles = #"<?xml version="1.0" encoding="UTF-8"?><styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><cellXfs count="2"><xf numFmtId="0"/><xf numFmtId="14"/></cellXfs></styleSheet>"#
        let workbook = #"<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><workbookPr\#(date1904 ? #" date1904="1""# : "")/><sheets/></workbook>"#
        let contentTypes = #"<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"/>"#

        var entries: [(String, Data)] = [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/sharedStrings.xml", Data(sst.utf8)),
            ("xl/styles.xml", Data(styles.utf8)),
        ]
        for (index, xml) in sheetXMLs.enumerated() {
            entries.append(("xl/worksheets/sheet\(index + 1).xml", Data(xml.utf8)))
        }
        return storedZip(entries)
    }

    static func xlsx(_ rows: [[WorkbookCell]], date1904: Bool = false) -> Data {
        xlsx(sheets: [rows], date1904: date1904)
    }

    // MARK: - XLS

    /// A BIFF8 workbook stream: globals (DATEMODE, SST, XF, …) then one worksheet substream per
    /// sheet. Every text cell is a LABELSST into one shared string table.
    static func biff(sheets: [[[WorkbookCell]]], date1904: Bool = false) -> Data {
        var shared: [String] = []
        func sharedIndex(_ text: String) -> Int {
            if let index = shared.firstIndex(of: text) { return index }
            shared.append(text)
            return shared.count - 1
        }
        // Collect shared strings first; the SST sits in the globals, before the sheets.
        for rows in sheets {
            for row in rows {
                for cell in row { if case .text(let text) = cell { _ = sharedIndex(text) } }
            }
        }

        var stream = Data()
        stream.append(record(0x0809, u16(0x0600) + u16(0x0005) + Data(count: 12)))   // BOF globals
        stream.append(record(0x0022, u16(date1904 ? 1 : 0)))                          // DATEMODE
        // XF 0: general; XF 1: built-in date format 14. Only bytes 2–3 (format id) are read.
        stream.append(record(0x00E0, u16(0) + u16(0) + Data(count: 16)))
        stream.append(record(0x00E0, u16(0) + u16(14) + Data(count: 16)))
        var sst = u32(UInt32(shared.count)) + u32(UInt32(shared.count))
        for text in shared { sst.append(unicodeString(text)) }
        stream.append(record(0x00FC, sst))
        stream.append(record(0x000A, Data()))                                         // EOF globals

        for rows in sheets {
            stream.append(record(0x0809, u16(0x0600) + u16(0x0010) + Data(count: 12)))  // BOF sheet
            for (r, row) in rows.enumerated() {
                for (c, cell) in row.enumerated() {
                    let head = u16(UInt16(r)) + u16(UInt16(c))
                    switch cell {
                    case .text(let text):
                        stream.append(record(0x00FD, head + u16(0) + u32(UInt32(sharedIndex(text)))))
                    case .number(let value):
                        stream.append(record(0x0203, head + u16(0) + u64(value.bitPattern)))
                    case .date(let serial):
                        stream.append(record(0x0203, head + u16(1) + u64(serial.bitPattern)))
                    case .formulaText(let text):
                        // Cached result type 0 (text): byte 0 = 0, bytes 6–7 = 0xFFFF.
                        let result = Data([0, 0, 0, 0, 0, 0, 0xFF, 0xFF])
                        stream.append(record(0x0006, head + u16(0) + result + Data(count: 8)))
                        stream.append(record(0x0207, unicodeString(text)))
                    case .empty:
                        break
                    }
                }
            }
            stream.append(record(0x000A, Data()))                                     // EOF sheet
        }
        return stream
    }

    static func xls(sheets: [[[WorkbookCell]]], date1904: Bool = false) -> Data {
        ole2(workbookStream: biff(sheets: sheets, date1904: date1904))
    }

    static func xls(_ rows: [[WorkbookCell]], date1904: Bool = false) -> Data {
        xls(sheets: [rows], date1904: date1904)
    }

    // MARK: - OLE2 container

    /// Header, one FAT sector, one directory sector, then the stream. The stream is padded to at
    /// least 4096 bytes so it lives in the main FAT, not the mini stream. Zero padding reads as
    /// empty records, which the BIFF reader skips.
    static func ole2(workbookStream: Data) -> Data {
        var stream = workbookStream
        if stream.count < 4096 { stream.append(Data(count: 4096 - stream.count)) }
        let sectorSize = 512
        let streamSectors = (stream.count + sectorSize - 1) / sectorSize
        precondition(streamSectors + 2 <= 128, "test workbook too large for one FAT sector")

        let endOfChain: UInt32 = 0xFFFF_FFFE
        let free: UInt32 = 0xFFFF_FFFF

        var header = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
        header.append(Data(count: 16))                  // CLSID
        header.append(u16(0x003E))                      // minor version
        header.append(u16(0x0003))                      // major version
        header.append(u16(0xFFFE))                      // byte order
        header.append(u16(9))                           // sector shift: 512
        header.append(u16(6))                           // mini sector shift: 64
        header.append(Data(count: 6))
        header.append(u32(0))                           // directory sectors (v3: 0)
        header.append(u32(1))                           // FAT sectors
        header.append(u32(1))                           // first directory sector
        header.append(u32(0))                           // transaction signature
        header.append(u32(4096))                        // mini stream cutoff
        header.append(u32(endOfChain))                  // first mini FAT sector
        header.append(u32(0))                           // mini FAT sectors
        header.append(u32(endOfChain))                  // first DIFAT sector
        header.append(u32(0))                           // DIFAT sectors
        header.append(u32(0))                           // DIFAT[0] = sector 0 is the FAT
        for _ in 1..<109 { header.append(u32(free)) }
        precondition(header.count == 512)

        var fat = Data()
        fat.append(u32(0xFFFF_FFFD))                    // sector 0: FAT itself
        fat.append(u32(endOfChain))                     // sector 1: directory
        for index in 0..<streamSectors {
            let sector = UInt32(2 + index)
            fat.append(u32(index == streamSectors - 1 ? endOfChain : sector + 1))
        }
        while fat.count < sectorSize { fat.append(u32(free)) }

        var directory = Data()
        directory.append(directoryEntry(name: "Root Entry", type: 5, start: endOfChain, size: 0))
        directory.append(directoryEntry(name: "Workbook", type: 2, start: 2, size: UInt32(stream.count)))
        while directory.count < sectorSize { directory.append(Data(count: 128)) }

        var file = header + fat + directory + stream
        let padded = 512 + (2 + streamSectors) * sectorSize
        if file.count < padded { file.append(Data(count: padded - file.count)) }
        return file
    }

    private static func directoryEntry(name: String, type: UInt8, start: UInt32, size: UInt32) -> Data {
        var entry = Data()
        var nameBytes = name.data(using: .utf16LittleEndian)!
        nameBytes.append(contentsOf: [0, 0])
        entry.append(nameBytes)
        entry.append(Data(count: 64 - nameBytes.count))
        entry.append(u16(UInt16(nameBytes.count)))      // 64: name length incl. NUL
        entry.append(type)                              // 66: object type
        entry.append(1)                                 // 67: colour (black)
        entry.append(u32(0xFFFF_FFFF))                  // 68: left sibling
        entry.append(u32(0xFFFF_FFFF))                  // 72: right sibling
        entry.append(u32(0xFFFF_FFFF))                  // 76: child
        entry.append(Data(count: 16 + 4 + 16))          // 80: CLSID, state bits, times
        entry.append(u32(start))                        // 116
        entry.append(u32(size))                         // 120
        entry.append(u32(0))                            // 124
        precondition(entry.count == 128)
        return entry
    }

    // MARK: - ZIP (stored)

    static func storedZip(_ entries: [(String, Data)]) -> Data {
        var body = Data()
        var central = Data()
        for (name, payload) in entries {
            let nameData = Data(name.utf8)
            let offset = UInt32(body.count)
            let crc = crc32(payload)

            body.append(u32(0x0403_4B50))
            body.append(u16(20)); body.append(u16(0)); body.append(u16(0))   // version, flags, stored
            body.append(u16(0)); body.append(u16(0))                         // time, date
            body.append(u32(crc))
            body.append(u32(UInt32(payload.count))); body.append(u32(UInt32(payload.count)))
            body.append(u16(UInt16(nameData.count))); body.append(u16(0))
            body.append(nameData)
            body.append(payload)

            central.append(u32(0x0201_4B50))
            central.append(u16(20)); central.append(u16(20)); central.append(u16(0)); central.append(u16(0))
            central.append(u16(0)); central.append(u16(0))
            central.append(u32(crc))
            central.append(u32(UInt32(payload.count))); central.append(u32(UInt32(payload.count)))
            central.append(u16(UInt16(nameData.count))); central.append(u16(0)); central.append(u16(0))
            central.append(u16(0)); central.append(u16(0)); central.append(u32(0))
            central.append(u32(offset))
            central.append(nameData)
        }
        var end = Data()
        end.append(u32(0x0605_4B50))
        end.append(u16(0)); end.append(u16(0))
        end.append(u16(UInt16(entries.count))); end.append(u16(UInt16(entries.count)))
        end.append(u32(UInt32(central.count))); end.append(u32(UInt32(body.count)))
        end.append(u16(0))
        return body + central + end
    }

    // MARK: - Bytes

    static func record(_ type: UInt16, _ body: Data) -> Data {
        u16(type) + u16(UInt16(body.count)) + body
    }

    /// BIFF8 unicode string: 2-byte count, option byte (wide), UTF-16LE characters.
    static func unicodeString(_ text: String) -> Data {
        let utf16 = text.data(using: .utf16LittleEndian)!
        return u16(UInt16(utf16.count / 2)) + Data([0x01]) + utf16
    }

    static func u16(_ value: UInt16) -> Data { Data([UInt8(value & 0xFF), UInt8(value >> 8)]) }
    static func u32(_ value: UInt32) -> Data {
        Data((0..<4).map { UInt8((value >> (8 * $0)) & 0xFF) })
    }
    static func u64(_ value: UInt64) -> Data {
        Data((0..<8).map { UInt8((value >> (8 * UInt64($0))) & 0xFF) })
    }

    private static func columnLetters(_ index: Int) -> String {
        var index = index + 1
        var letters = ""
        while index > 0 {
            let remainder = (index - 1) % 26
            letters = String(UnicodeScalar(65 + remainder)!) + letters
            index = (index - 1) / 26
        }
        return letters
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (0xEDB8_8320 & (0 &- (crc & 1))) }
        }
        return ~crc
    }
}
