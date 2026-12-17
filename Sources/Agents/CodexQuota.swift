import AppKit
import Darwin

enum CodexQuota {
    static var codexExecutable: URL? {
        let paths = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ]
        return paths.first(where:FileManager.default.isExecutableFile(atPath:)).map { URL(fileURLWithPath:$0) }
    }

    struct QuotaError: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    static func accountLimits(executable:URL) throws -> [UsageWindow] {
        let response = try readLimits(executable:executable)
        return UsageWindow.accountLimits(response, now:Date())
    }

    private static var ioFailure: QuotaError {
        QuotaError(detail:"Could not read Codex limits.")
    }

    private static func readLimits(executable:URL) throws -> [String:Any] {
        let process = Process(), sink = Pipe(), source = Pipe()
        let resolved = executable.resolvingSymlinksInPath()
        guard TrustedProviders.valid(resolved,id:"codex") else {
            throw QuotaError(detail:"Couldn’t verify the Codex helper.")
        }
        process.executableURL = resolved
        process.arguments = ["app-server","--stdio"]
        process.standardInput = sink; process.standardOutput = source; process.standardError = FileHandle.nullDevice
        try process.run()
        let input = sink.fileHandleForWriting
        let output = source.fileHandleForReading
        defer {
            try? input.close()
            try? output.close()
            if process.isRunning { process.terminate() }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 20
        let inFD = input.fileDescriptor, outFD = output.fileDescriptor
        guard fcntl(inFD,F_SETFL,O_NONBLOCK) != -1,
              fcntl(outFD,F_SETFL,O_NONBLOCK) != -1,
              fcntl(inFD,F_SETNOSIGPIPE,1) != -1 else { throw ioFailure }

        func wait(_ fd:Int32,_ events:Int16) throws {
            while true {
                let remaining = deadline - ProcessInfo.processInfo.systemUptime
                guard remaining > 0 else { throw ioFailure }
                var item = pollfd(fd:fd,events:events,revents:0)
                let result = poll(&item,1,Int32(ceil(remaining * 1000)))
                if result > 0 { return }
                if result == 0 || errno != EINTR { throw ioFailure }
            }
        }
        var buffer = Data()
        var received = 0
        func send(_ object:[String:Any]) throws {
            var data = try JSONSerialization.data(withJSONObject:object,options:[.withoutEscapingSlashes])
            guard data.count < 64 * 1024 * 1024 else { throw ioFailure }
            data.append(10)
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    try wait(inFD,Int16(POLLOUT))
                    let n = Darwin.write(inFD,bytes.baseAddress!.advanced(by:offset),bytes.count-offset)
                    if n > 0 { offset += n }
                    else if n == 0 || (errno != EAGAIN && errno != EINTR) { throw ioFailure }
                }
            }
        }
        var chunk = [UInt8](repeating:0,count:64 * 1024)
        func response(_ id:Int) throws -> [String:Any] {
            while true {
                if let newline = buffer.firstIndex(of:10) {
                    let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
                    guard let reply = try JSONSerialization.jsonObject(with:line) as? [String:Any],
                          reply["id"] as? Int == id else { continue }
                    guard let result = reply["result"] as? [String:Any] else {
                        throw QuotaError(detail:"Codex declined the request.")
                    }
                    return result
                }
                try wait(outFD,Int16(POLLIN))
                let count = Darwin.read(outFD,&chunk,chunk.count)
                if count < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard count > 0 else { throw ioFailure }
                received += count
                guard received <= 64 * 1024 * 1024 else {
                    throw QuotaError(detail:"Codex response exceeded the size limit.")
                }
                buffer.append(contentsOf:chunk.prefix(count))
            }
        }
        try send(["id":1,"method":"initialize","params":[
            "clientInfo":["name":"swallow","title":"Swallow","version":"0.1.1"],
            "capabilities":["experimentalApi":true]]])
        _ = try response(1)
        try send(["method":"initialized"])
        try send(["id":2,"method":"account/rateLimits/read"])
        return try response(2)
    }
}
