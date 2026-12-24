import AppKit
import SwiftUI

/// Tries to break what is seen: random and half-written replies, damaged chats, frantic clicking.
@MainActor enum Break {
    static func all() { replies(); speed(); store(); clicks(); box(); windows() }

    static func replies() {
        let bits = ["# ", "## ", "- ", "1. ", "> ", "```", "```swift\n", "|", "| a | b |\n", "|---|---|\n", "**", "*", "`", "~~~", "[x](https://a.b)", "[x](javascript:alert(1))", "\n", "\n\n", "\r\n", "   ", "\t",
                    "word ", "👩‍👩‍👧‍👦", "é", "שלום", "\\|", "\\", "---", "___", "1)", "<b>", "\u{0}", "\u{202E}", "https://x.y/z ", "🇩🇪", "9999999999. "]
        var seed = SystemRandomNumberGenerator(), differ = 0, first = ""
        let began = Date()
        for _ in 0..<1500 {
            let text = (0..<Int.random(in: 1...30, using: &seed)).map { _ in bits.randomElement(using: &seed)! }.joined()
            var whole = MarkdownParser(), growing = MarkdownParser()
            whole.read(text, live: false)
            // It arrives in pieces, cut at any character.
            var at = text.startIndex
            while at < text.endIndex { at = text.index(at, offsetBy: Int.random(in: 1...9, using: &seed), limitedBy: text.endIndex) ?? text.endIndex; growing.read(String(text[..<at]), live: true) }
            growing.read(text, live: false)
            if growing.blocks != whole.blocks { differ += 1; if first.isEmpty { first = text.debugDescription } }
            for b in whole.blocks { for r in [b.rich] + b.rows.flatMap({ $0 }) { for run in r.runs { if let l = run.link, l.scheme == "javascript" { Shot.check(false, "a dangerous link") } } } }
            _ = AnswerText.plain(text)
        }
        Shot.check(differ == 0, "1500 random replies look the same written slowly or at once (\(differ) differ) \(first)")
        Shot.check(Date().timeIntervalSince(began) < 30, "reading them takes \(Int(Date().timeIntervalSince(began) * 1000)) ms")
    }

    static func speed() {
        for (name, text) in [("one paragraph of 60,000 letters", String(repeating: "word and more ", count: 4300)), ("a table of 400 rows", "| a | b | c |\n|---|---|---|\n" + String(repeating: "| one | two | three |\n", count: 400)),
                             ("3000 list items", String(repeating: "- item with **bold**\n", count: 3000)), ("50,000 stars", String(repeating: "*", count: 50_000)), ("50,000 brackets", String(repeating: "[", count: 50_000)), ("20,000 quotes", String(repeating: "> ", count: 20_000))] {
            var p = MarkdownParser(); let t = Date(); p.read(text, live: true); let ms = Date().timeIntervalSince(t) * 1000
            let u = Date(); _ = AnswerText(text, scale: 1, size: 1, widest: 380); let box = Date().timeIntervalSince(u) * 1000
            Shot.check(ms < 1000 && box < 200, "\(name): read in \(Int(ms)) ms, answer box in \(Int(box)) ms")
        }
    }

    static func store() {
        let folder = URL.applicationSupportDirectory.appending(path: "Bubble"), file = folder.appending(path: "chats.json")
        func load(_ data: Data) -> ChatStore { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); try! data.write(to: file); return ChatStore() }
        let good = try! JSONEncoder().encode((0..<20).map { Chat(title: "Chat \($0)", messages: [Message(fromUser: true, text: "Hi { \"} [")]) })
        Shot.check(load(good).chats.count == 20, "whole chats load")
        Shot.check(load(good.dropLast(good.count / 2)).chats.count >= 8, "half a file keeps its whole chats")
        for (name, bad) in [("an empty file", Data()), ("letters", Data("hello".utf8)), ("null", Data("null".utf8)), ("random bytes", Data((0..<5000).map { _ in UInt8.random(in: 0...255) })), ("deep brackets", Data(String(repeating: "[", count: 100_000).utf8))] {
            let s = load(bad); Shot.check(s.chats.count == 1 && s.selected != nil, "\(name) instead of chats still opens")
        }
        let s = load(good)
        for _ in 0..<2000 {
            switch Int.random(in: 0..<7) {
            case 0: s.newChat()
            case 1: if let c = s.chats.randomElement() { s.delete(c.id) }
            case 2: s.send(["", "hello", String(repeating: "x", count: 3000), "\n\n"].randomElement()!)
            case 3: if let c = s.chats.randomElement() { s.rename(c.id, ["", " ", "New\nname", String(repeating: "n", count: 500)].randomElement()!) }
            case 4: if let c = s.chats.randomElement() { s.pin(c.id, Bool.random()) }
            case 5: s.selectedID = s.chats.randomElement()?.id
            default: if let id = s.selectedID { s.putReply(Message(fromUser: false, text: "reply"), in: id, final: Bool.random()) }
            }
            if s.selected == nil || s.chats.isEmpty { Shot.check(false, "a chat is always picked"); return }
        }
        Shot.check(Set(s.chats.map(\.id)).count == s.chats.count, "2000 random clicks on chats leave one picked and no doubles")
        Shot.wait(0.5)
        Shot.check((try? JSONDecoder().decode([Chat].self, from: Data(contentsOf: file))) != nil, "and a file that can be read again")
    }

    /// The real window, opened, closed and switched many times while a reply is written.
    static func clicks() {
        let s = Shot.store([normal, working, nasty] + others), model = BubbleModel(), assistant = Assistant(model: model, store: s, hands: NoHands(), makeBrain: { NoWork() })
        let talk = TalkMode(model: model, store: s, assistant: assistant, reflex: Reflex(hands: NoHands(), apps: [], front: { nil }))
        let host = NSHostingView(rootView: OverlayView(model: model, store: s, assistant: assistant, talk: talk, onDrag: { _ in }))
        host.frame = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        let reply = UUID(); var text = "", worst = 0.0
        for i in 0..<250 {
            let t = Date()
            switch Int.random(in: 0..<6) {
            case 0: model.isOpen ? model.close() : model.open()
            case 1: model.open(settings: true); SettingsPage.current = SettingsPage.allCases.randomElement()!
            case 2: s.selectedID = s.chats.randomElement()?.id
            case 3: s.newChat()
            case 4: model.answer = model.answer == nil ? String(repeating: "An answer. ", count: Int.random(in: 1...80)) : nil; model.answerNumber += 1
            default: model.setWindow(CGRect(x: 0, y: 0, width: Double.random(in: 1...5000), height: Double.random(in: 1...5000)))
            }
            text += "word \(i) **bold** "
            if let id = s.selectedID { s.putReply(Message(id: reply, fromUser: false, text: text), in: id, final: false) }
            Shot.wait(0.012)
            worst = max(worst, Date().timeIntervalSince(t))
        }
        Shot.check(worst < 0.6, "250 frantic clicks: the slowest answered in \(Int(worst * 1000)) ms")
        window.contentView = nil
    }

    static func box() {
        for size in [CGSize(width: 1440, height: 900), CGSize(width: 800, height: 500), CGSize(width: 5120, height: 2880)] {
            for look in [0.8, 1, 3] {
                let m = BubbleModel(); m.screenSize = size; AnswerLook.shared.size = look
                m.answer = String(repeating: "Some words in an answer. ", count: 100)
                var out = 0
                for x in stride(from: 0, through: size.width, by: size.width / 6) { for y in stride(from: 0, through: size.height, by: size.height / 6) {
                    m.anchor = m.clampAnchor(CGPoint(x: x, y: y))
                    if let r = m.answerRect, !CGRect(origin: .zero, size: size).contains(r) || r.intersects(m.logoRect.insetBy(dx: 4, dy: 4)) { out += 1 }
                } }
                Shot.check(out == 0, "answer box, text \(look), screen \(Int(size.width)): always on the screen and off the character (\(out) wrong)")
            }
        }
        AnswerLook.shared.reset()
    }

    static func windows() {
        let m = BubbleModel()
        for wanted in [CGSize(width: -5, height: 0), CGSize(width: 1e9, height: 1e9), CGSize(width: Double.nan, height: 10)] {
            m.setWindow(CGRect(origin: .zero, size: wanted)); let s = m.openSize
            Shot.check(s.width >= 400 && s.width <= 1440 && s.height >= 200 && s.height <= 900, "a window of \(wanted.width) by \(wanted.height) becomes \(s.width) by \(s.height)")
        }
    }
}
