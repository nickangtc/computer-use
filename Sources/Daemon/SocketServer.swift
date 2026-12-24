import Foundation
import Darwin

final class UnixSocketServer {
    private let socketPath: String
    private var serverFD: Int32 = -1
    private var running = false
    private let acceptQueue = DispatchQueue(label: "dev.computer-use.accept", qos: .userInitiated)
    private let workerQueue = DispatchQueue(label: "dev.computer-use.worker", qos: .userInitiated, attributes: .concurrent)
    private let handler: (CURequest) -> CUResponse

    init(socketPath: String, handler: @escaping (CURequest) -> CUResponse) {
        self.socketPath = socketPath
        self.handler = handler
    }

    func start() throws {
        let dir = (socketPath as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Ignore SIGPIPE globally so client disconnects never crash the daemon
        signal(SIGPIPE, SIG_IGN)
        unlink(socketPath)

        serverFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard serverFD >= 0 else {
            throw NSError(domain: "UnixSocketServer", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "socket() failed"])
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count <= maxLen else {
            close(serverFD)
            throw NSError(domain: "UnixSocketServer", code: 1, userInfo: [NSLocalizedDescriptionKey: "Socket path too long"])
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dst in
                for i in 0..<pathBytes.count {
                    dst[i] = pathBytes[i]
                }
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindRes = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(serverFD, sockPtr, addrLen)
            }
        }
        guard bindRes == 0 else {
            let err = errno
            close(serverFD)
            throw NSError(domain: "UnixSocketServer", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "bind() failed: \(String(cString: strerror(err)))"])
        }

        // Restrict socket strictly to current user
        chmod(socketPath, 0o600)

        guard listen(serverFD, 32) == 0 else {
            let err = errno
            close(serverFD)
            throw NSError(domain: "UnixSocketServer", code: Int(err), userInfo: [NSLocalizedDescriptionKey: "listen() failed"])
        }

        running = true
        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        running = false
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
        // Ignore SIGPIPE globally so client disconnects never crash the daemon
        signal(SIGPIPE, SIG_IGN)
        unlink(socketPath)
    }

    private func acceptLoop() {
        while running {
            var clientAddr = sockaddr()
            var clientLen: socklen_t = socklen_t(MemoryLayout<sockaddr>.size)
            let clientFD = accept(serverFD, &clientAddr, &clientLen)
            if clientFD < 0 {
                if !running { break }
                continue
            }
            workerQueue.async { [weak self] in
                self?.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ fd: Int32) {
        defer { close(fd) }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            data.append(contentsOf: buf[0..<n])
            if let nlIndex = data.firstIndex(of: 0x0A) {
                data = data.subdata(in: 0..<nlIndex)
                break
            }
        }

        let response: CUResponse
        if let req = try? JSONDecoder().decode(CURequest.self, from: data) {
            response = handler(req)
        } else {
            response = .failure(id: "unknown", error: "Invalid JSON request")
        }

        if var encoded = try? JSONEncoder().encode(response) {
            encoded.append(0x0A)
            encoded.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var written = 0
                let total = encoded.count
                while written < total {
                    let w = write(fd, base.advanced(by: written), total - written)
                    if w <= 0 { break }
                    written += w
                }
            }
        }
    }
}
