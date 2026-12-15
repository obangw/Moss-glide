import AppKit
import CoreText
import ImageIO

func syntheticBrowserPage(_ opened:Bool, scrolled: Bool = false) throws -> Data {
    guard let context = CGContext(data:nil,width:1120,height:700,bitsPerComponent:8,bytesPerRow:0,
                                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw NorthError("无法创建测试画布。") }
    context.setFillColor(CGColor(gray:1,alpha:1))
    context.fill(CGRect(x:0,y:0,width:1120,height:700))
    func draw(_ line:String, _ y:CGFloat, _ size:CGFloat) {
        let font = CTFontCreateWithName("Helvetica" as CFString,size,nil)
        let string = NSAttributedString(string:line,attributes:[.font:font])
        context.textPosition = CGPoint(x:65,y:y)
        CTLineDraw(CTLineCreateWithAttributedString(string),context)
    }
    draw(opened ? "https://arxiv.org/list/cs.CL/recent" : "New Tab",628,22)
    if opened {
        draw("arXiv   /   Computation and Language",510,38)
        draw("Recent submissions   |   Synthetic test fixture",440,24)
        if scrolled {
            draw("[3]   Deep Amber in the Winter Light",332,32)
            draw("[4]   Green Bayes on a Silver River",248,32)
        } else {
            draw("[1]   Silver Kites in a Synthetic Sky",332,32)
            draw("[2]   Cloud Classifiers for Sample Data",248,32)
            draw("More papers below",80,22)
        }
    }
    let data = NSMutableData()
    guard let image=context.makeImage(), let encoder=CGImageDestinationCreateWithData(data,"public.jpeg" as CFString,1,nil)
        else { throw NorthError("合成画面创建失败。") }
    CGImageDestinationAddImage(encoder,image,nil)
    guard CGImageDestinationFinalize(encoder) else { throw NorthError("合成画面编码失败。") }
    return data as Data
}

/// Opt-in cloud test. Only generated bitmaps and a fixed task leave the process.
/// No actual desktop, keyboard, microphone, browser or MOSS account is involved.
@MainActor func testNorthIntegration(multi: Bool = false) async throws {
    let key = NorthCredential.load()
    guard !key.isEmpty else { throw NorthError("请先配置 NORTHCUA_API_KEY 或在应用设置中保存凭证。") }
    let url = "https://arxiv.org/list/cs.CL/recent"
    let title = "Silver Kites in a Synthetic Sky"
    let third = "Deep Amber in the Winter Light"
    let goal = multi ?
        "请用 open_url 打开 \(url)，找出第 1 和第 3 篇论文的完整英文标题。页面一次只显示两篇，需要向下滚动。最后一起报告两个原题。" :
        "请用 open_url 打开 \(url)，根据页面读取第一篇文章的英文原题并报告。只需要第一条标题。"
    let frames = try [syntheticBrowserPage(false), syntheticBrowserPage(true), syntheticBrowserPage(true,scrolled:true)]
    var count = 0, position = 0
    var loop = NorthLoop(snapshot:{ frames[position] },decide:{ key,goal,jpeg,history,timeout in
        count += 1
        let request = try NorthCUA.request(key:key,goal:goal,jpeg:jpeg,history:history,timeout:timeout)
        let session = MossAccess.session(resourceTimeout:request.timeoutInterval)
        defer { session.invalidateAndCancel() }
        let (data,response) = try await session.data(for:request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        typealias Object = [String:Any]
        if let envelope = try? JSONSerialization.jsonObject(with:data) as? Object,
           let first = (envelope["choices"] as? [Object])?.first, let msg = first["message"] as? Object,
           let calls = msg["tool_calls"] as? [Object] {
            for call in calls {
                if let tool = call["function"] as? Object, let name = tool["name"] as? String,
                   let args = tool["arguments"] as? String, let fields = try? JSONSerialization.jsonObject(with:Data(args.utf8)) as? Object {
                    print("Step",count,String(name.prefix(60)).replacingOccurrences(of:key,with:"…"),fields.keys.sorted())
                }
            }
        }
        let decision = try NorthCUA.parse(data,status:status)
        switch decision {
        case .unstructured(let draft): print("Plain draft",count,"contains expected titles:",draft.contains(title),draft.contains(third))
        case .finish(_,false): print("Incomplete",count)
        case .blocked: print("Blocked",count)
        default: break
        }
        return decision
    },perform:{ action in
        if position == 0, action.actionName == "open_url", action.reviewText == url {
            position = 1
            return "已向浏览器请求打开网页 arxiv.org，请核对新画面"
        }
        if multi, position == 1, action.actionName == "scroll", action.summary.contains("向下") {
            position = 2
            return "已滚动，请核对新画面"
        }
        throw NorthError("模型未选择预期的操作，测试已结束。")
    },status:{_ in},delay:{_ in})
    loop.stepLimit = multi ? 5 : 2
    let output = try await loop.run(goal:goal,key:key)
    print("Read title:",output.contains(title),"Confirmed:",output.hasPrefix("NorthCUA 观察结果"))
    guard count <= loop.stepLimit, position == (multi ? 2 : 1), output.hasPrefix("NorthCUA 观察结果"),
          output.contains(title), !multi || output.contains(third) else {
        throw NorthError("模型未正确返回合成页面上的目标标题。")
    }
    print(multi ? "PASS NorthCUA-Pro live API → open_url → scroll → verified both titles across screens" :
        "PASS NorthCUA-Pro live API → open_url → new synthetic frame → verified first title")
}
