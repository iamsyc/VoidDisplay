import Darwin

public enum TestPortAllocator {
    private static let portRange: ClosedRange<UInt16> = 20_000...59_999

    /// This only selects a candidate. Verify the listener after the app binds.
    public static func availableCandidate() -> UInt16? {
        randomPortCandidates(count: 32).first { port in
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
        }
    }

    public static func randomUnprivilegedPort() -> UInt16 {
        randomPortCandidates(count: 1).first ?? 20_000
    }

    public static func randomPortCandidates(count: Int) -> [UInt16] {
        guard count > 0 else { return [] }

        let boundedCount = min(
            count,
            Int(portRange.upperBound - portRange.lowerBound + 1)
        )
        var generator = SystemRandomNumberGenerator()
        var used = Set<UInt16>()
        var ports: [UInt16] = []
        ports.reserveCapacity(boundedCount)

        while ports.count < boundedCount {
            let candidate = UInt16.random(in: portRange, using: &generator)
            guard used.insert(candidate).inserted else { continue }
            ports.append(candidate)
        }
        return ports
    }
}
