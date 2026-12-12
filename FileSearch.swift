import AppKit

/// Searches the existing Spotlight index. Each invocation has its own output
/// pipe, so cancelling a search cannot publish rows into the following one.
@MainActor final class FileSearch {
    private var debounce: Task<Void, Never>?
    private var running: [Process] = []

    func stop() {
        debounce?.cancel()
        debounce = nil
        for process in running where process.isRunning { process.terminate() }
        running.removeAll()
    }

    private func literal(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if "\\\"*?".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    func find(_ term: String, completion: @escaping ([URL], Set<URL>, Bool) -> Void) {
        stop()
        debounce = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self else { return }
            var nameHits: [URL]?
            var bodyHits: [URL]?
            func publish() {
                guard let nameHits else { return }
                let named = Set(nameHits)
                completion(nameHits + (bodyHits ?? []).filter { !named.contains($0) }, named, bodyHits != nil)
            }
            let nameTerms = term.split(whereSeparator: { $0.isWhitespace }).map {
                "kMDItemFSName == \"*" + self.literal(String($0)) + "*\"cd"
            }
            gather(nameTerms.joined(separator: " && ")) { urls in
                func rank(_ url: URL) -> Int {
                    let name = url.lastPathComponent
                    if name.localizedStandardCompare(term) == .orderedSame || url.deletingPathExtension().lastPathComponent.localizedStandardCompare(term) == .orderedSame { return 0 }
                    return name.range(of: term, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) == nil ? 2 : 1
                }
                nameHits = urls.map { ($0,rank($0)) }.sorted { $0.1 < $1.1 }.map { $0.0 }
                publish()
            }
            gather("kMDItemTextContent == \"" + literal(term) + "*\"cd") { urls in
                bodyHits = urls
                publish()
            }
        }
    }

    private func gather(_ expression: String, completion: @escaping ([URL]) -> Void) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        process.arguments = ["-0", "(" + expression + ") && (kMDItemContentTypeTree == 'public.data' || kMDItemContentTypeTree == 'public.content')"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { completion([]); return }
        running.append(process)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let input = pipe.fileHandleForReading
            var paths: [URL] = []
            var pending = Data()
            while paths.count < 40, let block = try? input.read(upToCount: 8192), !block.isEmpty {
                pending.append(block)
                while let end = pending.firstIndex(of: 0), paths.count < 40 {
                    if let path = String(data: pending[..<end], encoding: .utf8) { paths.append(URL(fileURLWithPath: path)) }
                    pending.removeSubrange(...end)
                }
            }
            try? input.close()
            let results = paths
            DispatchQueue.main.async { [weak self] in
                guard let self, let index = running.firstIndex(of: process) else { return }
                running.remove(at: index)
                if process.isRunning { process.terminate() }
                completion(results)
            }
        }
    }
}
