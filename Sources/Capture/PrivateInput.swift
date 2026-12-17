import Foundation
import Darwin

enum PrivateInput {
    static func containedFile(_ url:URL, in root:URL, type:String) -> URL? {
        guard url.isFileURL, root.isFileURL, url.pathExtension == type else { return nil }
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        let child = url.resolvingSymlinksInPath().standardizedFileURL
        guard child.path.hasPrefix(base.path + "/"), child.pathExtension == type,
              (try? child.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile) == true else { return nil }
        return child
    }

    static func openRegularFile(_ url:URL) throws -> FileHandle {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let fd = open(url.path,O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        var file = stat()
        guard fstat(fd,&file) == 0, (file.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    }

    static func read(_ url:URL, limit:Int) throws -> Data {
        let file = try openRegularFile(url)
        defer { try? file.close() }
        return try read(file,limit:limit)
    }

    static func read(_ file:FileHandle, limit:Int) throws -> Data {
        var result = Data()
        while let chunk = try file.read(upToCount:min(256 * 1024, limit + 1 - result.count)), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= limit else {
                throw NSError(domain:"Swallow.Attachments",code:2,userInfo:[
                    NSLocalizedDescriptionKey:"This file exceeds the \(limit.formatted(.byteCount(style:.memory))) size limit."
                ])
            }
        }
        return result
    }
}
