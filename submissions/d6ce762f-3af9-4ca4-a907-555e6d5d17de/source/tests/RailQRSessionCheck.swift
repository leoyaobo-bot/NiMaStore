import Foundation

final class QRFixture: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    private static var phase=0
    private static var polls = 0

    override func startLoading() {
        guard let url = request.url, url.host == "kyfw.12306.cn" else {
            client?.urlProtocol(self,didFailWithError:URLError(.badURL))
            return
        }
        if request.httpMethod=="GET" {
            let expected=["/otn/login/userLogin","/otn/passport","/otn/login/userLogin","/otn/view/index.html"]
            guard Self.phase < expected.count, url.path==expected[Self.phase] else {
                client?.urlProtocol(self,didFailWithError:URLError(.badURL));return
            }
            Self.phase+=1
            let location=Self.phase==1 ? "/otn/passport?redirect=%2Fotn%2Flogin%2FuserLogin":"/otn/view/index.html"
            let redirect=Self.phase%2==1
            let response=HTTPURLResponse(url:url,statusCode:redirect ? 302:200,httpVersion:nil,headerFields:redirect ? ["Location":location]:[:])!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let payload: String
        switch url.path {
        case "/passport/web/create-qr64":
            payload = #"{"result_code":"0","image":"VEVTVA==","uuid":"example"}"#
        case "/passport/web/checkqr":
            Self.polls += 1
            payload = ["0","1","3","2"].indices.contains(Self.polls-1)
                ? "{\"result_code\":\"\(["0","1","3","2"][Self.polls-1])\"}" : "{}"
        case "/passport/web/auth/uamtk":
            guard Self.phase==2 else {
                let r=HTTPURLResponse(url:url,statusCode:302,httpVersion:nil,headerFields:["Location":"/otn/passport"])!
                client?.urlProtocol(self,didReceive:r,cacheStoragePolicy:.notAllowed)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            precondition(Self.polls == 4)
            payload = #"{"result_code":0,"newapptk":"test"}"#
        case "/otn/uamauthclient":
            payload = #"{"result_code":0}"#
        case "/otn/login/checkUser":
            precondition(Self.phase==4)
            payload = #"{"status":true,"data":{"flag":true}}"#
        default:
            client?.urlProtocol(self,didFailWithError:URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main enum RailQRSessionCheck {
    @MainActor static func main() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [QRFixture.self]
        let login = RailQRSession(transport:RailHTTP(cookies:[],configuration:config))
        let qr = try await login.createCode()
        precondition(qr == Data("TEST".utf8))
        for state: RailQRSession.State in [.waiting,.scanned,.expired] {
            let actual = try await login.poll()
            precondition(actual == state)
        }
        _ = try await login.createCode()
        let final:RailQRSession.State
        do { final=try await login.poll() } catch {print(error.localizedDescription);exit(1)}
        precondition(final == .authenticated)
        print("原生扫码会话通过：等待、已扫码、过期和服务端会话生效")
    }
}
