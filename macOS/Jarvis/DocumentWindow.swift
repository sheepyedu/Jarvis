import Foundation

/// Offsets belong to the original UTF-8 file. Decode the entire scalar at the
/// right edge and leave any overlapping continuation bytes out of the next page.
struct DocumentWindow: Sendable {
    static let pageSize: Int64 = 24 * 1024
    let text: String
    let index: Int64
    let count: Int64
    let version: RemoteFileStat

    static func bounds(_ size: Int64, page: Int64, rich: Bool) throws -> Range<Int64> {
        guard page >= 0, size >= 0, page <= max(0, size - 1) / pageSize else {
            throw RemoteMediaError.fileChangedDuringRead
        }
        if rich && size <= 512 * 1024 && page == 0 { return 0..<size }
        let start = page * pageSize
        return start..<(start + min(size - start, pageSize + 3))
    }

    init(_ data: Data, page: Int64, version: RemoteFileStat, rich: Bool) throws {
        let span = try Self.bounds(version.size, page: page, rich: rich)
        guard data.count == span.count else { throw RemoteMediaError.fileChangedDuringRead }
        let entire = page == 0 && span.count == version.size && (rich || version.size <= Self.pageSize)
        let bytes = [UInt8](data)
        var lo = 0
        if page > 0 { while lo < min(3, bytes.count), bytes[lo] & 0xc0 == 0x80 { lo += 1 } }
        var hi = entire ? bytes.count : min(bytes.count, Int(Self.pageSize))
        while hi < bytes.count, bytes[hi] & 0xc0 == 0x80 { hi += 1 }
        guard let decoded = String(bytes:bytes[lo..<hi], encoding:.utf8) else { throw RemoteMediaError.invalidReply }
        self.text = decoded
        self.version = version
        self.index = page
        self.count = entire ? 1 : max(0, version.size - 1) / Self.pageSize + 1
    }

    private init(mail: String, version: RemoteFileStat) {
        self.text = mail
        self.version = version
        self.index = 0
        self.count = 1
    }

    static func load(file: TranscriptFile, root: URL, remote: ChatRemoteContext?,
                     page: Int64, previous: RemoteFileStat?) async throws -> Self {
        let rich = ["md","markdown","html","htm","svg","mmd","mermaid"].contains(file.ext)
        if let remote {
            let path = try RemoteFilePreviewReader.resolve(context:remote,path:file.path)
            let api = RemoteFilePreviewReader().backend
            let info = try await api.stat(context:remote,path:path)
            guard info.isRegular, previous?.matches(info) != false else { throw RemoteMediaError.fileChangedDuringRead }
            let span = try bounds(info.size, page:page, rich:rich)
            var bytes = Data()
            while bytes.count < span.count {
                try Task.checkCancellation()
                let length = min(RemoteMediaLimits.readChunkSize, span.count - bytes.count)
                let offset = span.lowerBound + Int64(bytes.count)
                let reply = try await api.readChunk(context:remote,path:path,offset:offset,length:length)
                try info.validate(reply, offset:offset, length:length)
                bytes.append(reply.data)
            }
            guard info.matches(try await api.stat(context:remote,path:path)) else { throw RemoteMediaError.fileChangedDuringRead }
            return try Self(bytes, page:page, version:info, rich:rich)
        }
        return try await Task.detached(priority: .userInitiated) {
            guard let url = file.regular(in:root) else { throw RemoteMediaError.notRegular }
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { throw RemoteMediaError.notRegular }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc:true)
            defer { try? handle.close() }
            func statNow() throws -> RemoteFileStat {
                var meta = stat()
                guard fstat(fd,&meta) == 0, meta.st_mode & S_IFMT == S_IFREG else { throw RemoteMediaError.notRegular }
                return .init(path:"\(meta.st_dev):\(meta.st_ino):\(meta.st_mtimespec.tv_nsec):\(meta.st_ctimespec.tv_nsec)",
                             size:meta.st_size, mtime:Double(meta.st_mtimespec.tv_sec), ctime:Double(meta.st_ctimespec.tv_sec),
                             isRegular:true, mime:"",kind:"")
            }
            let info = try statNow()
            guard previous?.matches(info) != false else { throw RemoteMediaError.fileChangedDuringRead }
            if file.ext == "eml" {
                guard info.size <= 16 << 20, let data = try handle.read(upToCount: Int(info.size)),
                      data.count == info.size, info.matches(try statNow()), file.regular(in: root) == url
                else { throw RemoteMediaError.fileChangedDuringRead }
                return try Self(mail: MaterialDocument.read(data, ext: "eml"), version: info)
            }
            let span = try bounds(info.size, page:page, rich:rich)
            try handle.seek(toOffset:UInt64(span.lowerBound))
            let bytes = span.isEmpty ? Data() : try handle.read(upToCount:span.count) ?? Data()
            guard info.matches(try statNow()), file.regular(in:root) == url else { throw RemoteMediaError.fileChangedDuringRead }
            return try Self(bytes,page:page,version:info,rich:rich)
        }.value
    }
}
