import Foundation
import Network

/// Hands the browser extension's recordings tab the sound, film and pictures of a recording,
/// straight from the SigmaFlow folder (docs/mockups/browser-extension.html; Paper
/// Explorations, "Browser extension version 1", 30 Nov 2026).
///
/// Native messaging carries at most 1 MB to the browser per message, and a filmed meeting is
/// close to a gigabyte an hour, so the files are not sent that way. This answers plain HTTP
/// on 127.0.0.1 only, at a port picked at launch, and only for an address carrying this
/// launch's token, which the extension learns over its native port and nowhere else. It only
/// serves files inside the SigmaFlow folder, and the staging folder a live recording's
/// photos and screenshots sit in until Stop, never writes, and keeps nothing. Byte ranges
/// are honoured, so a long recording seeks without being read from the start.
final class RecordingServer: @unchecked Sendable {
    static let shared = RecordingServer()

    /// A fresh one each launch: an old address stops working when SigmaFlow quits.
    let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()

    private let queue = DispatchQueue(label: "com.grj.sigmaflow.recording-server", qos: .userInitiated)
    private let lock = NSLock()
    private var listener: NWListener?
    private var port: UInt16 = 0
    /// Folders whose files may be served: the SigmaFlow folder, set from the main actor.
    private var roots: [String] = []
    private static let piece = 256 * 1024

    private init() {}

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard listener == nil else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        parameters.acceptLocalOnly = true
        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                guard let self, case .ready = state, let port = listener?.port?.rawValue else { return }
                self.lock.lock()
                self.port = port
                self.lock.unlock()
            }
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            Log.app.error("recording server: \(error.localizedDescription, privacy: .public)")
        }
    }

    func allow(_ folders: [URL]) {
        lock.lock()
        roots = folders.map { $0.standardizedFileURL.path }
        lock.unlock()
    }

    /// The address for a file, or nil until the server is listening.
    func address(for file: URL) -> String? {
        lock.lock()
        let port = port
        lock.unlock()
        guard port != 0 else { return nil }
        let encoded = Data(file.standardizedFileURL.path.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let ext = file.pathExtension.isEmpty ? "" : ".\(file.pathExtension.lowercased())"
        return "http://127.0.0.1:\(port)/\(token)/\(encoded)\(ext)"
    }

    // MARK: Answering

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, _, error in
            guard let self, error == nil, let data, let request = String(data: data, encoding: .utf8) else {
                connection.cancel()
                return
            }
            self.answer(request, on: connection)
        }
    }

    private func answer(_ request: String, on connection: NWConnection) {
        let lines = request.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, parts[0] == "GET" || parts[0] == "HEAD" else { return refuse(405, on: connection) }
        let isHead = parts[0] == "HEAD"
        let pieces = parts[1].split(separator: "/")
        guard pieces.count == 2, pieces[0] == token, let file = Self.decode(String(pieces[1])) else {
            return refuse(404, on: connection)
        }
        lock.lock()
        let roots = roots
        lock.unlock()
        let path = file.standardizedFileURL.resolvingSymlinksInPath().path
        guard roots.contains(where: { path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }),
              let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? Int,
              let handle = FileHandle(forReadingAtPath: path)
        else { return refuse(404, on: connection) }

        var start = 0
        var end = size - 1
        var partial = false
        if let range = lines.first(where: { $0.lowercased().hasPrefix("range:") }),
           let spec = range.split(separator: "=").last {
            let ends = spec.split(separator: "-", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            if ends.count == 2 {
                if let from = Int(ends[0]) {
                    start = from
                    if let to = Int(ends[1]) { end = min(to, size - 1) }
                } else if let last = Int(ends[1]) {
                    start = max(0, size - last)
                }
                partial = true
            }
        }
        guard size > 0, start <= end, start < size else {
            try? handle.close()
            return refuse(416, on: connection, extra: "Content-Range: bytes */\(size)\r\n")
        }
        let length = end - start + 1
        var head = partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: \(Self.type(of: file))\r\n"
        head += "Content-Length: \(length)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        if partial { head += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
        head += "Access-Control-Allow-Origin: chrome-extension://\(BrowserBridge.extensionID)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, !isHead else {
                try? handle.close()
                connection.cancel()
                return
            }
            try? handle.seek(toOffset: UInt64(start))
            self.send(handle, left: length, on: connection)
        })
    }

    private func send(_ handle: FileHandle, left: Int, on connection: NWConnection) {
        guard left > 0, let data = try? handle.read(upToCount: min(Self.piece, left)), !data.isEmpty else {
            try? handle.close()
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                connection.cancel()
            })
            return
        }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                // The page stopped listening: a seek, or the tab closed.
                try? handle.close()
                connection.cancel()
                return
            }
            self.send(handle, left: left - data.count, on: connection)
        })
    }

    private func refuse(_ status: Int, on connection: NWConnection, extra: String = "") {
        let reason = [404: "Not Found", 405: "Method Not Allowed", 416: "Range Not Satisfiable"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: 0\r\n\(extra)Connection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }

    private static func decode(_ piece: String) -> URL? {
        let name = piece.split(separator: ".").first.map(String.init) ?? piece
        var base64 = name.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64), let path = String(data: data, encoding: .utf8) else { return nil }
        return URL(fileURLWithPath: path)
    }

    private static func type(of file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "m4a": "audio/mp4"
        case "mp4": "video/mp4"
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        default: "application/octet-stream"
        }
    }
}
