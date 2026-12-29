import Darwin
import Foundation

enum UnixSocketError: Error, LocalizedError {
    case failed(String)

    var errorDescription: String? {
        if case .failed(let what) = self { "Aura's tool connection could not be \(what)." } else { nil }
    }
}

/// The few socket calls the tool server and its bridge need.
enum UnixSocket {
    static func listener(at path: String) throws -> Int32 {
        let descriptor = try make()
        unlink(path)
        var address = try address(for: path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(descriptor, 4) == 0 else {
            close(descriptor)
            throw UnixSocketError.failed("opened")
        }
        return descriptor
    }

    static func connection(to path: String) throws -> Int32 {
        let descriptor = try make()
        var address = try address(for: path)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            close(descriptor)
            throw UnixSocketError.failed("reached")
        }
        return descriptor
    }

    static func write(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                if count <= 0 { return false }
                sent += count
            }
            return true
        }
    }

    /// Reads until the other side closes, handing over whatever arrives.
    static func readAll(from descriptor: Int32, _ receive: (Data) -> Bool) {
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0, receive(Data(buffer[0..<count])) else { return }
        }
    }

    private static func make() throws -> Int32 {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw UnixSocketError.failed("created") }
        // A closed peer must not kill the app with SIGPIPE.
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return descriptor
    }

    private static func address(for path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw UnixSocketError.failed("named: its path is too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { target in
            bytes.withUnsafeBytes { target.copyMemory(from: $0) }
        }
        return address
    }
}
