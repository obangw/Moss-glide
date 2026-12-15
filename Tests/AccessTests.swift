import Foundation

func testAccess() throws {
    let fake = "example-test-only"
    for entry in [fake, "  \(fake)\n", "Bearer \(fake)", "Authorization: bearer \(fake)",
                  "export MOSS_API_KEY='\(fake)'", "MOSS_API_KEY=\"\(fake)\"", "\u{200B}\(fake)"] {
        let key = try MossAccess.token(entry)
        precondition(key == fake)
        for endpoint in [MossAccess.Endpoint.models, .realtime] {
            let request = MossAccess.request(endpoint, token: key)
            precondition(request.url?.host == "api.mosi.cn")
            precondition(request.httpMethod == "GET")
            precondition(request.url?.absoluteString.contains(fake) == false)
            precondition(request.value(forHTTPHeaderField:"Authorization") == "Bearer " + fake)
        }
    }
    for invalid in ["  ", "sk-***", "foo\nbar", "Bearer secret with spaces", "<API Key>", "sk-…"] {
        precondition((try? MossAccess.token(invalid)) == nil)
    }
    let success = Data(#"{"object":"list","data":[{"id":"moss-live-1.1"}]}"#.utf8)
    let missing = Data(#"{"object":"list","data":[{"id":"something-else"}]}"#.utf8)
    let denied = Data(#"{"error":{"message":"iam api key auth failed","type":"permission_error"}}"#.utf8)
    func result(_ bytes: Data, _ status: Int, _ ws: Int) -> MossAccess.Report {
        let reply = HTTPURLResponse(url: MossAccess.Endpoint.realtime.url, statusCode: ws,
                                    httpVersion:"HTTP/1.1", headerFields:["x-trace-id":"abcdabcd12341234"])!
        return MossAccess.report(MossAccess.parse(bytes, status:status), handshake:.init(reply))
    }
    precondition(result(success, 200, 101).success)
    precondition(!result(success, 200, 403).success)
    precondition(result(success, 200, 403).text.contains("密钥验证通过"))
    precondition(result(success, 200, 403).text.contains("abcdabcd12341234"))
    precondition(result(missing, 200, 403).text.contains("未列出"))
    precondition(result(denied, 403, 403).text.contains("未接受"))
    let untrusted = Data(#"{"error":{"message":"echo example-test-only"}}"#.utf8)
    precondition(!result(untrusted,403,403).text.contains(fake))
    precondition(!result(Data("html".utf8), 200, 101).success)
    precondition(result(Data("html".utf8), 403, 403).text.contains("代理"))
}
