import Foundation

/// Puts `data` in the place of a file and gives what it took the place of, also when another program put that there in
/// the last moment. `Data.write` with `.atomic` renames over it, and then nobody has seen it; its tags are gone as well.
/// `replace.rs` does it the same way, but gives way to the other program.
func replace(_ file: URL, with data: Data) throws -> [Data] {
    func hidden() -> URL { file.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).docdazi-tmp") }
    func failure(_ code: CocoaError.Code) -> CocoaError { CocoaError(code, userInfo: [NSFilePathErrorKey: file.path]) }
    let new = hidden()
    var displaced: [URL] = []
    do {
        try data.write(to: new, options: .withoutOverwriting)
        var there = stat()
        if stat(file.path, &there) == 0 {
            // A folder has the name now.
            guard there.st_mode & S_IFMT == S_IFREG else { throw failure(.fileWriteUnknown) }
            try FileManager.default.setAttributes([.posixPermissions: Int(there.st_mode & 0o7777)], ofItemAtPath: new.path)
            dress(new, as: file, made: there.st_birthtimespec)
        }
        let written = try FileHandle(forReadingFrom: new)
        try written.synchronize()
        try written.close()
        if try canSwap(new), try move(new, file, RENAME_SWAP) == 0 {
            displaced = [new]
        } else {
            // The place is made free, and taken only while it is.
            repeat {
                let aside = hidden()
                if try move(file, aside, RENAME_EXCL) == 0 { displaced.append(aside) }
            } while try move(new, file, RENAME_EXCL) != 0
        }
    } catch {
        try? FileManager.default.removeItem(at: new)
        if let last = displaced.last { _ = try? move(last, file, RENAME_EXCL) }
        switch error {
        case let error as CocoaError: throw failure(error.code)
        case let error as POSIXError where [.EPERM, .EACCES].contains(error.code): throw failure(.fileWriteNoPermission)
        default: throw failure(.fileWriteUnknown)
        }
    }
    // Not before, or it could keep `new` from being deleted.
    if let old = displaced.first, let list = acl_get_file(old.path, ACL_TYPE_EXTENDED) {
        if acl_set_file(file.path, ACL_TYPE_EXTENDED, list) != 0 { said("access list", file) }
        acl_free(UnsafeMutableRawPointer(list))
    }
    return try displaced.map { url in
        let there = try Data(contentsOf: url)
        try FileManager.default.removeItem(at: url)
        return there
    }
}

/// The file a link leads to, also when that is gone; any other is its own.
func fileBehind(_ url: URL) -> URL {
    let file = url.resolvingSymlinksInPath()
    guard let gone = try? FileManager.default.destinationOfSymbolicLink(atPath: file.path) else { return file }
    return URL(fileURLWithPath: gone, relativeTo: file.deletingLastPathComponent()).absoluteURL
}

/// Gives a new file what else the old one has: Finder tags and other extended attributes, and the date it was made. The
/// text is saved without them too. (`copyfile` would write the quarantine mark anew.)
private func dress(_ new: URL, as old: URL, made: timespec) {
    var names = [CChar](repeating: 0, count: max(0, listxattr(old.path, nil, 0, 0)))
    names.removeLast(names.count - max(0, listxattr(old.path, &names, names.count, 0)))
    // The system's own note of which program wrote the file.
    for name in names.split(separator: 0).map({ String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self) }) where name != "com.apple.provenance" {
        var value = [UInt8](repeating: 0, count: max(0, getxattr(old.path, name, nil, 0, 0, 0)))
        if getxattr(old.path, name, &value, value.count, 0, 0) != value.count || setxattr(new.path, name, value, value.count, 0, 0) != 0 { said(name, old) }
    }
    var made = made, which = attrlist()
    which.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
    which.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
    if setattrlist(new.path, &which, &made, MemoryLayout<timespec>.size, 0) != 0 { said("creation date", old) }
}

private func said(_ what: String, _ file: URL) { NSLog("DocDazi: %@: %@ not kept: %s", file.path, what, strerror(errno)) }

/// Only APFS. Others have no swap, or say so and lose the names of the files (FAT32 in macOS 27).
private func canSwap(_ file: URL) throws -> Bool {
    var disk = statfs()
    guard statfs(file.path, &disk) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    return withUnsafeBytes(of: disk.f_fstypename) { $0.prefix { $0 != 0 }.elementsEqual("apfs".utf8) }
}

/// 0, or ENOENT where there is nothing to move and EEXIST where the place is taken. Throws anything else.
private func move(_ from: URL, _ to: URL, _ how: Int32) throws -> Int32 {
    if renamex_np(from.path, to.path, UInt32(how)) == 0 { return 0 }
    var code = errno
    // exFAT and some network drives cannot look and move at once.
    if code == ENOTSUP, how == RENAME_EXCL {
        var there = stat()
        if lstat(to.path, &there) == 0 { return EEXIST }
        if rename(from.path, to.path) == 0 { return 0 }
        code = errno
    }
    guard [ENOENT, EEXIST].contains(code) else { throw POSIXError(.init(rawValue: code) ?? .EIO) }
    return code
}
