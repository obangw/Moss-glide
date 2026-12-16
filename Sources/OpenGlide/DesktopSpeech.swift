import Foundation

/// Classify only narrow, unambiguous *complete* utterances. An unknown
/// sentence supersedes the old goal. A filler is never an approval.
enum DesktopSpeech {
    case acknowledgement, progress, refinement, instruction

    init(_ content: String) {
        let ends = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        let words = content.lowercased().trimmingCharacters(in: ends)
        let key = words.replacingOccurrences(of: " ", with: "")
        if ["嗯","嗯嗯","哦","噢","唔","好","好的","知道了","明白了","ok","okay","uh-huh","mm-hmm"].contains(key) {
            self = .acknowledgement
        } else if ["进度怎么样","怎么了","进展如何","现在进展如何","现在进度怎么样","做到哪了","做到哪一步了",
                   "现在做到哪一步了","找到几篇了","现在找到几篇了","你找到几篇了","你现在找到几篇了",
                   "查到几篇了","howisitgoing","anyupdates","whatsyourprogress"].contains(key) {
            self = .progress
        } else if ["只看","只要","只查","仅看","筛选","改成","改为","改看","改查","换成","换到","我说的是",
                   "我的意思是","更正","补充","只保留","限定","再加","打开第","看看第","点第","only ","instead ","change it to "]
                    .contains(where: words.hasPrefix) {
            self = .refinement
        } else {
            self = .instruction
        }
    }
}
