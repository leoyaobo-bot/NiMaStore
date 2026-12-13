import Foundation
import Network
import Synchronization

enum NetworkClock {
    private static func uptime() -> Double { ProcessInfo.processInfo.systemUptime }

    static func sample() async throws -> [String:Double] {
        let started = uptime()
        for host in ["ntp.aliyun.com", "ntp.tencent.com"] {
            if let epoch = await read(host) {
                return ["epochMs":epoch * 1000, "processingMs":(uptime() - started) * 1000]
            }
        }
        throw RailError("暂时无法校时。")
    }

    private static func read(_ host: String) async -> Double? {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label:"rail.clock")
            let connection = NWConnection(host:NWEndpoint.Host(host), port:123, using:.udp)
            let done = Mutex(false)
            @Sendable func finish(_ value: Double?) {
                guard done.withLock({ completed in
                    if completed { return false }
                    completed = true
                    return true
                }) else { return }
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning:value)
            }
            var request = Data(repeating:0,count:48)
            request[0] = 0x23
            for i in 40..<48 { request[i] = UInt8.random(in:0...255) }
            let packet = request
            connection.stateUpdateHandler = { state in
                switch state {
                case .failed, .cancelled: finish(nil)
                case .ready:
                    let sent = uptime()
                    connection.send(content:packet, completion:.contentProcessed { error in
                        if error != nil { finish(nil) }
                    })
                    connection.receiveMessage { data, _, _, error in
                        let rtt = uptime() - sent
                        guard error == nil, let data, data.count >= 48, rtt < 0.8,
                              data[0] & 7 == 4, data[0] >> 6 != 3, (1...15).contains(data[1]),
                              data[24..<32] == packet[40..<48] else { finish(nil); return }
                        func timestamp(_ offset: Int) -> Double {
                            let raw = data[offset..<offset+8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
                            return Double(raw) / 4294967296
                        }
                        let receive = timestamp(32), transmit = timestamp(40)
                        let processing = transmit - receive
                        guard receive > 0, transmit > 0, processing >= 0, processing <= rtt + 0.001 else { finish(nil); return }
                        let epoch = transmit - 2208988800
                        let era = ((Date().timeIntervalSince1970 - epoch) / 4294967296).rounded()
                        finish(epoch + era * 4294967296 + max(0, rtt - processing)/2)
                    }
                default: break
                }
            }
            queue.asyncAfter(deadline:.now()+1.8) { finish(nil) }
            connection.start(queue:queue)
        }
    }
}
