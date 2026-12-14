import Darwin

/// One directory entry. `name` points into the reader's buffer and is only
/// valid inside the callback that receives the entry.
struct BulkEntry {
    let name: UnsafePointer<CChar>
    var type: UInt32 = 0
    /// Bytes allocated on disk (what `du` reports).
    var allocated: Int64 = 0
    /// Identifies the data shared by APFS clones; 0 when unknown.
    var cloneID: UInt64 = 0
    /// How many files on the volume share `cloneID`; 0 when unknown.
    var cloneRefs: UInt32 = 0
    var linkCount: UInt32 = 1
    var fileID: UInt64 = 0
    var modified: Int = 0

    var isDirectory: Bool { type == VDIR.rawValue }
}

/// Reads directories with `getattrlistbulk`: one system call returns the
/// attributes of hundreds of entries, far cheaper than a `stat` per file.
/// Not thread safe: use one reader per thread.
final class BulkDirReader {
    private static let capacity = 128 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: BulkDirReader.capacity, alignment: 16)
    private var request = attrlist()

    private static let cmnError = attrgroup_t(bitPattern: ATTR_CMN_ERROR)
    private static let cmnName = attrgroup_t(ATTR_CMN_NAME)
    private static let cmnType = attrgroup_t(ATTR_CMN_OBJTYPE)
    private static let cmnModified = attrgroup_t(ATTR_CMN_MODTIME)
    private static let cmnFileID = attrgroup_t(ATTR_CMN_FILEID)
    private static let fileLinks = attrgroup_t(ATTR_FILE_LINKCOUNT)
    private static let fileAllocated = attrgroup_t(ATTR_FILE_ALLOCSIZE)
    private static let extCloneID = attrgroup_t(ATTR_CMNEXT_CLONEID)
    private static let extCloneRefs = attrgroup_t(ATTR_CMNEXT_CLONE_REFCNT)

    init() {
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | Self.cmnError | Self.cmnName
            | Self.cmnType | Self.cmnModified | Self.cmnFileID
        request.fileattr = Self.fileLinks | Self.fileAllocated
        // The private size (ATTR_CMNEXT_PRIVATESIZE) is deliberately not asked
        // for: APFS walks the extents of every file to answer, which doubles
        // the time of a scan. The clone attributes below cost nothing.
        request.forkattr = Self.extCloneID | Self.extCloneRefs
    }

    deinit { buffer.deallocate() }

    /// Calls `body` for every entry of `path`. Returns false when the
    /// directory cannot be opened (missing, no permission, or a symlink).
    /// Symbolic links inside it are reported as entries and never followed.
    @discardableResult
    func read(_ path: String, _ body: (BulkEntry) -> Void) -> Bool {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        while true {
            let count = getattrlistbulk(fd, &request, buffer, Self.capacity, UInt64(FSOPT_ATTR_CMN_EXTENDED))
            guard count > 0 else { break }
            var record = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(record.loadUnaligned(as: UInt32.self))
                var field = record + 4
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size
                record += length

                // Attributes are packed in bit order inside each group, except
                // the error, which always comes first.
                var failed = false
                if returned.commonattr & Self.cmnError != 0 {
                    failed = field.loadUnaligned(as: UInt32.self) != 0
                    field += 4
                }
                guard returned.commonattr & Self.cmnName != 0 else { continue }
                let nameRef = field.loadUnaligned(as: attrreference_t.self)
                var entry = BulkEntry(name: (field + Int(nameRef.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                field += MemoryLayout<attrreference_t>.size
                if failed { continue }

                if returned.commonattr & Self.cmnType != 0 {
                    entry.type = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                if returned.commonattr & Self.cmnModified != 0 {
                    entry.modified = field.loadUnaligned(as: timespec.self).tv_sec
                    field += MemoryLayout<timespec>.size
                }
                if returned.commonattr & Self.cmnFileID != 0 {
                    entry.fileID = field.loadUnaligned(as: UInt64.self)
                    field += 8
                }
                if returned.fileattr & Self.fileLinks != 0 {
                    entry.linkCount = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                if returned.fileattr & Self.fileAllocated != 0 {
                    entry.allocated = field.loadUnaligned(as: Int64.self)
                    field += 8
                }
                if returned.forkattr & Self.extCloneID != 0 {
                    entry.cloneID = field.loadUnaligned(as: UInt64.self)
                    field += 8
                }
                if returned.forkattr & Self.extCloneRefs != 0 {
                    entry.cloneRefs = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                body(entry)
            }
        }
        return true
    }
}
