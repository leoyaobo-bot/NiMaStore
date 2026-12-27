import Foundation
import JavaScriptCore

@MainActor
final class RailHTTP {
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let passportPaths: Set<String> = [
        "/passport/web/create-qr64", "/passport/web/checkqr", "/passport/web/auth/uamtk"
    ]
    private static let origin = URL(string:"https://kyfw.12306.cn")!
    private let session: URLSession
    private let js = JSContext()!

    init(cookies: [HTTPCookie], configuration config: URLSessionConfiguration = .ephemeral) {
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.urlCache = nil
        session = URLSession(configuration:config, delegate:Redirects(), delegateQueue:nil)
        for cookie in cookies where ["12306.cn","kyfw.12306.cn"].contains(cookie.domain.trimmingCharacters(in:CharacterSet(charactersIn:"."))) {
            session.configuration.httpCookieStorage?.setCookie(cookie)
        }
        let bridge: @convention(block) (String, String, String, JSValue, JSValue) -> Void = { [weak self] path, method, body, resolve, reject in
            guard let self else { reject.call(withArguments:["铁路会话已关闭。"]); return }
            Task { @MainActor in
                do { resolve.call(withArguments:[try await self.request(path,method:method,body:body)]) }
                catch { reject.call(withArguments:[error.localizedDescription]) }
            }
        }
        js.setObject(bridge, forKeyedSubscript:"nativeRequest" as NSString)
        js.evaluateScript("""
            const location = {origin:'https://kyfw.12306.cn'};
            const AbortSignal = {timeout:() => null};
            class URLSearchParams {
              constructor(fields = {}) { this.fields = fields; }
              toString() {
                return Object.entries(this.fields).map(([key,value]) =>
                  encodeURIComponent(key) + '=' + encodeURIComponent(value)).join('&');
              }
            }
            function fetch(path, options = {}) {
              return new Promise((resolve,reject) => nativeRequest(path,options.method || 'GET',
                options.body?.toString() || '',resolve,reject)).then(response => ({
                  status:response.status, redirectHost:response.redirectHost, redirectKind:response.redirectKind,
                  ok:response.status >= 200 && response.status < 300,
                  redirected:response.status >= 300 && response.status < 400,
                  headers:{get:name => response.headers[name.toLowerCase()] || null},
                  json:async () => JSON.parse(response.body), text:async () => response.body
                }));
            }
            """)
    }

    func clearOrder(_ key:String) { js.objectForKeyedSubscript("orders")?.deleteProperty(key) }

    deinit { session.invalidateAndCancel() }

    private func request(_ path: String, method: String, body: String, login:Bool=false) async throws -> [String:Any] {
        guard ["GET","POST"].contains(method),
              let components = URLComponents(string:path), let decoded = components.percentEncodedPath.removingPercentEncoding,
              components.host == nil, components.scheme == nil, components.fragment == nil,
              (decoded.hasPrefix("/otn/") || Self.passportPaths.contains(decoded)), !decoded.contains(".."), !decoded.contains("\\"),
              let url = URL(string:path,relativeTo:Self.origin)?.absoluteURL,
              url.host == Self.origin.host, url.scheme == Self.origin.scheme else {
            throw RailError("无法确认铁路请求地址。")
        }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
        request.httpMethod = method
        let cookies = session.configuration.httpCookieStorage?.cookies(for:url) ?? []
        if let header = HTTPCookie.requestHeaderFields(with:cookies)["Cookie"] {
            request.setValue(header,forHTTPHeaderField:"Cookie")
        }
        if login {
            let ref = decoded.hasSuffix("/checkUser") ? "/otn/view/index.html" :
                (decoded.hasSuffix("/uamtk") || decoded.hasSuffix("/uamauthclient") ? "/otn/passport":"/otn/resources/login.html")
            request.setValue(Self.origin.absoluteString+ref,forHTTPHeaderField:"Referer")
        }
        let readsForm = decoded == "/otn/confirmPassenger/initDc"
        if readsForm || decoded == "/otn/leftTicket/submitOrderRequest" {
            request.setValue(Self.origin.absoluteString + "/otn/leftTicket/init",forHTTPHeaderField:"Referer")
        }
        if readsForm {
            request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",forHTTPHeaderField:"Accept")
        } else {
            request.setValue("XMLHttpRequest",forHTTPHeaderField:"X-Requested-With")
        }
        if method == "POST" {
            request.setValue(Self.origin.absoluteString,forHTTPHeaderField:"Origin")
            let contentType = readsForm ? "application/x-www-form-urlencoded" : "application/x-www-form-urlencoded; charset=UTF-8"
            request.setValue(contentType,forHTTPHeaderField:"Content-Type")
            request.httpBody = Data(body.utf8)
        }
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse else { throw RailError("铁路未返回 HTTP 响应。") }
        let headers = http.allHeaderFields.reduce(into:[String:String]()) { fields, pair in
            if let key = pair.key as? String, ["content-type","retry-after"].contains(key.lowercased()) {
                fields[key.lowercased()] = pair.value as? String
            }
        }
        var responseData: [String:Any] = ["status":http.statusCode,"headers":headers,"body":String(decoding:data,as:UTF8.self)]
        if let location = http.value(forHTTPHeaderField:"Location"),
           let destination = URL(string:location,relativeTo:url)?.host,
           destination == "12306.cn" || destination.hasSuffix(".12306.cn") {
            responseData["redirectHost"] = destination
        }
        // Pass only a category to diagnostics. Never follow a booking redirect.
        if readsForm, http.statusCode==302,
           let location=http.value(forHTTPHeaderField:"Location"),
           let target=URL(string:location,relativeTo:url)?.absoluteURL,
           target.scheme=="https",target.user==nil,target.password==nil,(target.port ?? 443)==443 {
            switch (target.host,target.path) {
            case ("kyfw.12306.cn","/otn/resources/login.html"),("kyfw.12306.cn","/otn/login/init"),
                 ("kyfw.12306.cn","/otn/login/userLogin"): responseData["redirectKind"]="login"
            case ("www.12306.cn","/"),("www.12306.cn","/index"),("www.12306.cn","/index/index.html"),
                 ("kyfw.12306.cn","/otn/view/index.html"): responseData["redirectKind"]="home"
            case ("kyfw.12306.cn","/otn/leftTicket/init"): responseData["redirectKind"]="query"
            default:break
            }
        }
        return responseData
    }

    // Navigation is limited to the two same-origin login transitions. Do not
    // follow arbitrary redirects or execute the returned document.
    func loginTransition(afterExchange:Bool) async throws {
        let expected=afterExchange ? "/otn/view/index.html":"/otn/passport"
        let stage=afterExchange ? "完成购票登录":"初始化购票会话"
        let referer=afterExchange ? "/otn/passport":"/otn/resources/login.html"
        var url=Self.origin.appendingPathComponent("otn/login/userLogin")
        for index in 0...1 {
            try Task.checkCancellation()
            var req=URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData)
            req.setValue(Self.origin.absoluteString+referer,forHTTPHeaderField:"Referer")
            req.setValue("text/html,application/xhtml+xml",forHTTPHeaderField:"Accept")
            let response:URLResponse
            do { (_,response)=try await session.data(for:req) }
            catch { throw RailError("\(stage)网络异常（\((error as NSError).code)）。") }
            guard let http=response as? HTTPURLResponse else { throw RailError("\(stage)未收到响应。") }
            if http.statusCode==200 { return }
            guard index==0, [301,302,303,307,308].contains(http.statusCode),
                  let location=http.value(forHTTPHeaderField:"Location"),
                  let next=URL(string:location,relativeTo:url)?.absoluteURL,
                  next.scheme=="https",next.host==Self.origin.host,next.port==nil || next.port==443,
                  next.user==nil,next.password==nil,next.path==expected else {
                throw RailError("\(stage)未完成（HTTP \(http.statusCode)）。")
            }
            url=next
        }
    }

    func loginJSON(_ path:String,fields:[String:String],stage:String) async throws -> [String:Any] {
        try Task.checkCancellation()
        var allowed=CharacterSet.alphanumerics
        allowed.insert(charactersIn:"-._~")
        let body=fields.sorted{$0.key<$1.key}.map { key,value in
            key+"="+(value.addingPercentEncoding(withAllowedCharacters:allowed) ?? "")
        }.joined(separator:"&")
        let response:[String:Any]
        do { response=try await request(path,method:"POST",body:body,login:true) }
        catch { throw RailError("\(stage)网络异常（\((error as NSError).code)）。") }
        let status=response["status"] as? Int ?? 0
        guard status==200 else { throw RailError("\(stage)未完成（HTTP \(status)）。") }
        guard let body=response["body"] as? String,
              let result=try? JSONSerialization.jsonObject(with:Data(body.utf8)) as? [String:Any] else {
            throw RailError("\(stage)未收到有效的铁路数据。")
        }
        return result
    }

    func postJSON(_ path: String, fields: [String:String]) async throws -> [String:Any] {
        try await evaluate("""
            const reply = await fetch(path,{method:'POST',body:new URLSearchParams(fields)});
            if (!reply.ok) throw new Error('HTTP '+reply.status);
            return reply.json();
            """,args:["path":path,"fields":fields])
    }

    func evaluate(_ source: String, args: [String:Any]) async throws -> [String:Any] {
        let names = args.keys.sorted()
        guard let fn = js.evaluateScript("(async function(\(names.joined(separator:","))){\n\(source)\n})"),
              let promise = fn.call(withArguments:names.map{args[$0] as Any}) else {
            throw RailError("铁路请求脚本无法执行。")
        }
        return try await withCheckedThrowingContinuation { continuation in
            let success: @convention(block) (JSValue) -> Void = { value in
                if let result = value.toDictionary() as? [String:Any] { continuation.resume(returning:result) }
                else { continuation.resume(throwing:RailError("铁路未返回可识别的结果。")) }
            }
            let failure: @convention(block) (JSValue) -> Void = { _ in
                continuation.resume(throwing:RailError("铁路 HTTP 请求未完成。"))
            }
            promise.invokeMethod("then",withArguments:[success,failure])
        }
    }
}
