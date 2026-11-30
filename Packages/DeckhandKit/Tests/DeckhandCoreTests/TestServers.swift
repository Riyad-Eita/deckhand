import Foundation
/// Shell that returns once local test servers on these ports answer (a fixed sleep is too short on slow CI runners).
func waitForPorts(_ ports: Int...) -> String {
    ports.map { "i=0; until curl -s -o /dev/null --max-time 1 http://127.0.0.1:\($0)/ || [ $i -ge 200 ]; do i=$((i+1)); sleep 0.1; done" }
        .joined(separator: "; ")
}

/// A TCP port nothing listens on right now, chosen by the system (random ranges collide when suites run in parallel).
func freePort() -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    addr.sin_port = 0
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) } }
    _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
    return Int(UInt16(bigEndian: addr.sin_port))
}
