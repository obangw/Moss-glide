import Foundation

/// One source for the two official endpoints and the Authorization header.
/// https://platform.moss.cn/docs/reference/moss-live
/// https://platform.moss.cn/docs/reference/models/
enum MossAccess {
    enum Endpoint {
        case models, realtime
        var url: URL {
            switch self {
            case .models: return URL(string: "https://api.mosi.cn/v1/models")!
            case .realtime: return URL(string: "wss://api.mosi.cn/v1/realtime?model=moss-live-1.1")!
            }
        }
    }
    struct InvalidInput: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    /// Accept a bare token or a copied Bearer header / shell assignment.
    /// Never concatenate lines or silently remove whitespace inside a secret.
    static func token(_ value: String) throws -> String {
        let space = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:"\u{feff}\u{200b}"))
        var key = value.trimmingCharacters(in: space)
        if key.isEmpty { throw InvalidInput("请填写 MOSS API Key，或选择离线练习。") }
        guard !key.unicodeScalars.contains(where: CharacterSet.newlines.contains) else {
            throw InvalidInput("请只粘贴一行密钥。")
        }
        for prefix in ["export ", "MOSS_API_KEY=", "Authorization:", "Bearer "] {
            if let range = key.range(of: prefix, options: [.caseInsensitive, .anchored]) {
                key = String(key[range.upperBound...]).trimmingCharacters(in: space)
            }
        }
        if key.count >= 2, let first = key.first, ["'", "\"", "\u{0060}"].contains(first), key.last == first {
            key = String(key.dropFirst().dropLast()).trimmingCharacters(in: space)
        }
        if key.contains("***") || key.contains("…") || key.contains("...") || key.contains("••") {
            throw InvalidInput("检测到打码或省略符。请粘贴控制台创建时显示的完整密钥。")
        }
        guard !key.isEmpty, key.utf8.count <= 2048, key.utf8.allSatisfy({ (33...126).contains($0) }),
              !key.contains("\""), !key.contains("'"), !key.contains("<"), !key.contains(">") else {
            throw InvalidInput("密钥含有空格、引号或其他多余字符，请只粘贴完整密钥。")
        }
        return key
    }

    static func request(_ endpoint: Endpoint, token: String) -> URLRequest {
        var request = URLRequest(url: endpoint.url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if endpoint == .models { request.timeoutInterval = 8 }
        return request
    }

    static func session(resourceTimeout: TimeInterval? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        if let resourceTimeout { config.timeoutIntervalForResource = resourceTimeout }
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    struct Handshake {
        let status: Int
        let trace: String?
        init(_ response: HTTPURLResponse) {
            status = response.statusCode
            trace = cleanReference(response.value(forHTTPHeaderField: "x-trace-id"))
        }
    }

    struct Report {
        let success: Bool
        let text: String
        init(_ text: String, success: Bool = false) {
            self.success = success
            self.text = text
        }
    }

    private static func cleanReference(_ value: String?) -> String? {
        guard let value, (16...64).contains(value.count),
              value.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        return value
    }

    enum Catalog {
        case listed, missing, failed(String)
    }

    static func parse(_ data: Data, status: Int) -> Catalog {
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any]
        if status == 200 {
            guard json?["object"] as? String == "list", let rows = json?["data"] as? [[String:Any]] else {
                return .failed("模型列表不是 MOSS 的 JSON 格式，请检查网络代理。")
            }
            let live = rows.compactMap { $0["id"] as? String }.contains {
                $0 == "moss-live-1.1" || $0 == "moss-live-1.0" || $0.hasPrefix("moss-live-1.1-")
            }
            return live ? .listed : .missing
        }
        // Treat error text as untrusted. Classify known signatures, never show raw
        // response text, a reflected request header, or any part of the key.
        let err = json?["error"] as? [String:Any]
        let message = (err?["message"] as? String ?? "").lowercased()
        let kind = err?["type"] as? String
        let prefix = "模型列表 HTTP \(status)"
        if message.contains("missing bearer") {
            return .failed("\(prefix)，服务端没收到 Bearer 头。请检查网络代理。")
        }
        if kind == "safety_guardrail_blocked" { return .failed("\(prefix)，服务端安全策略拦截。") }
        if message.contains("iam api key auth failed") || message.contains("invalid api key") ||
            kind == "authentication_error" {
            return .failed("\(prefix)，MOSS 未接受这份凭证。请核对平台和完整密钥。")
        }
        switch status {
        case 401,403:
            return .failed(err == nil ? "\(prefix)，未收到 MOSS 错误结构，请检查网关或代理。" :
                           "\(prefix)，请检查账号权限、密钥状态或平台访问策略。")
        case 402: return .failed("\(prefix)，请检查账户计费状态。")
        case 429: return .failed("\(prefix)，请求受限，请稍后再试。")
        default: return .failed("\(prefix)，暂时无法验证密钥。")
        }
    }

    static func report(_ catalog: Catalog, handshake: Handshake?) -> Report {
        let ws = handshake.map { "实时握手 HTTP \($0.status)" } ?? "实时握手未收到 HTTP 响应"
        let trace = handshake?.trace.map { "\n追踪号 " + $0 } ?? ""
        switch catalog {
        case .failed(let detail): return Report((handshake != nil ? ws + "。" : "") + detail + trace)
        case .listed, .missing:
            if handshake?.status == 101 { return Report("模型列表验证通过，MOSS-Live 1.1 实时握手成功。", success: true) }
            let prefix: String
            if case .missing = catalog { prefix = "密钥可查模型，但未列出 Live 1.1。"
            } else { prefix = "密钥验证通过，已列出 Live 1.1。" }
            let note: String
            switch handshake?.status {
            case 401,403: note = "请检查实时接口权限或网络策略。"
            case 429: note = "请检查并发限制。"
            case 402: note = "请检查计费状态。"
            default: note = "请检查 WebSocket 网络连接。"
            }
            return Report(prefix + ws + "。" + note + trace)
        }
    }

    /// A failed real handshake is never replayed. A manual check upgrades the
    /// connection only and never sends attach_session or media.
    static func check(token: String, previous: Handshake? = nil) async throws -> Report {
        let network = session()
        defer { network.invalidateAndCancel() }
        let catalog: Catalog
        do {
            let (bytes, response) = try await network.data(for: request(.models, token: token))
            catalog = parse(bytes, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            try Task.checkCancellation()
            return report(.failed("模型列表连接失败，请检查网络。"), handshake: previous)
        }
        try Task.checkCancellation()
        if let previous { return report(catalog, handshake: previous) }
        if case .failed = catalog { return report(catalog, handshake: nil) }
        let handshake = try await upgrade(request(.realtime, token: token), network)
        return report(catalog, handshake: handshake)
    }

    static func upgrade(_ request: URLRequest, _ network: URLSession) async throws -> Handshake? {
        var wsRequest = request
        wsRequest.timeoutInterval = 8
        let socket = network.webSocketTask(with: wsRequest)
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        socket.resume()
        for _ in 0..<80 {
            try Task.checkCancellation()
            if let response = socket.response as? HTTPURLResponse {
                return Handshake(response)
            }
            if socket.state == .completed { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        return (socket.response as? HTTPURLResponse).map(Handshake.init)
    }
}
