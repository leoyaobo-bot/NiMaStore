import Foundation

/// The native login uses a single ephemeral HTTP session from QR creation through verification.
@MainActor
final class RailQRSession {
    enum State: Equatable { case waiting, scanned, expired, authenticated }

    let transport: RailHTTP
    private var challenge: String?

    init(transport: RailHTTP) { self.transport = transport }

    func createCode() async throws -> Data {
        challenge = nil
        let reply = try await transport.loginJSON("/passport/web/create-qr64",fields:["appid":"otn"],stage:"获取二维码")
        guard Self.code(reply) == "0", let uuid = reply["uuid"] as? String,
              !uuid.isEmpty, let image = reply["image"] as? String,
              let data = Data(base64Encoded:image), !data.isEmpty else {
            throw RailError("未能读取二维码。")
        }
        challenge = uuid
        return data
    }

    func poll() async throws -> State {
        guard let uuid = challenge else { return .expired }
        let reply = try await transport.loginJSON("/passport/web/checkqr",fields:["appid":"otn","uuid":uuid],stage:"查询扫码状态")
        guard challenge == uuid else { return .expired }
        switch Self.code(reply) {
        case "0": return .waiting
        case "1": return .scanned
        case "3":
            challenge = nil
            return .expired
        case "2":
            // The user has confirmed in the railway app. Complete the same-site exchange
            // with a new token issued for this session, then verify the order-domain login.
            challenge = nil
            try await transport.loginTransition(afterExchange:false)
            let auth = try await transport.loginJSON("/passport/web/auth/uamtk",fields:["appid":"otn"],stage:"核验扫码授权")
            guard Self.code(auth) == "0", let token = auth["newapptk"] as? String, !token.isEmpty else {
                throw RailError("未能核实扫码授权。")
            }
            let client = try await transport.loginJSON("/otn/uamauthclient",fields:["tk":token],stage:"建立购票会话")
            guard Self.code(client) == "0" else { throw RailError("未能建立购票会话。") }
            try await transport.loginTransition(afterExchange:true)
            let login = try await transport.loginJSON("/otn/login/checkUser",fields:[:],stage:"确认登录状态")
            guard login["status"] as? Bool == true, (login["data"] as? [String:Any])?["flag"] as? Bool == true else {
                throw RailError("未能核实购票会话，请重新扫码。")
            }
            return .authenticated
        default: throw RailError("未能识别扫码状态。")
        }
    }

    private static func code(_ reply: [String:Any]) -> String? {
        reply["result_code"] as? String ?? (reply["result_code"] as? Int).map(String.init)
    }
}
