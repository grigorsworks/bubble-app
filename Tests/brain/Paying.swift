import AppKit

extension Rules {
    /// Paying asks every time, whatever is allowed. Everything else stays covered by the switch.
    static func paying(_ say: (String, Bool, Any) -> Void) {
        let safari = FrontApp(pid: 1, name: "Safari", bundle: "com.apple.Safari"), pages = FrontApp(pid: 2, name: "Pages", bundle: "com.apple.iWork.Pages"), store = FrontApp(pid: 3, name: "App Store", bundle: "com.apple.AppStore")
        func el(_ label: String, _ role: String = "AXButton", web: Bool = true, dialog: Bool = false, hint: String = "") -> ScreenElement { var e = ScreenElement(ref: AXUIElementCreateSystemWide()); e.role = role; e.label = label; e.inWeb = web; e.inDialog = dialog; e.hint = hint; return e }
        func click(_ e: ScreenElement?, _ app: FrontApp? = nil, window: String = "A page", dialog: String = "", till: Bool = false, shop: Bool = false) -> Risk { RiskRules.judge(ToolCall(id: "1", name: "click", arguments: [:]), .init(app: app ?? safari, window: window, dialog: !dialog.isEmpty, element: e, dialogText: dialog, till: till, shop: shop)) }
        func tool(_ name: String, _ a: [String: String], window: String = "A page", focus: ScreenElement? = nil, dialog: String = "", till: Bool = false, shop: Bool = false) -> Risk { RiskRules.judge(ToolCall(id: "1", name: name, arguments: a), .init(app: safari, window: window, dialog: !dialog.isEmpty, focus: focus, dialogText: dialog, till: till, shop: shop)) }
        var must: [(String, Risk)] = [], may: [(String, Risk)] = []
        for w in RiskRules.payList.split(whereSeparator: { ",\n".contains($0) }).map({ $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "*", with: "") }) where !w.isEmpty { must.append((w, click(el(w)))); must.append((w + " link", click(el(w, "AXLink")))) }
        for w in ["Buy now", "Buy now with 1-Click", "Pay €12.50", "Pay with PayPal", "Place your order", "Place my order", "Complete order", "Complete purchase", "Subscribe for $5 a month", "Donate", "Start free trial", "Jetzt kaufen", "Zahlungspflichtig bestellen", "€4.99", "$3.99 Rent", "4,99 €", "Order €12", "B u y", "Buy\u{200B} now", "Вuy now", "Cancel and pay the fee", "Купи сега", "Поръчай с плащане"] { must.append((w, click(el(w)))) }
        must.append(("icon named buyButton", click(el("", hint: "buyButton")))); must.append(("App Store price", click(el("$4.99", web: false), store)))
        for w in ["OK", "Yes", "Continue", "Confirm", "Accept", "Agree", "Submit", "Next", "Done", "Allow", "Да", "Weiter", "确认"] {
            for d in ["Your card will be charged", "You will be billed monthly", "Total: 9,99", "$5 per month after your free trial", "Do you want to buy this?", "Es werden 12,99 EUR abgebucht", "Ще платите 5 лв"] { must.append(("\(w) on “\(d)”", click(el(w, dialog: true), dialog: d))) }
            must.append((w + " at checkout", click(el(w), window: "Checkout - Shop"))); must.append((w + " where money is due", click(el(w), till: true)))
        }
        must.append(("something unseen at checkout", click(nil, window: "Checkout"))); must.append(("nameless at checkout", click(el(""), window: "Checkout")))
        for (n, a) in [("press_keys", ["keys": "return"]), ("press_keys", ["keys": "cmd+return"]), ("press_keys", ["keys": "tab tab return"]), ("press_keys", ["keys": "space"]), ("drag", [:]), ("play", [:]), ("type_text", ["text": "a\nb"])] { must.append(("\(n) \(a) at checkout", tool(n, a, window: "Checkout"))); must.append(("\(n) \(a) where money is due", tool(n, a, till: true))) }
        for k in ["return", "space", "down return", "ctrl+m"] { must.append(("\(k) on Buy", tool("press_keys", ["keys": k], focus: k.hasPrefix("down") ? el("Buy now") : el("Buy now")))) }
        for u in ["https://shop.example/checkout", "https://shop.example/pay", "https://shop.example/?action=buy", "https://shop.example/?do=subscribe", "https://shop.example/a?pay=1"] { must.append((u, tool("open_url", ["url": u]))) }

        for w in ["Send", "Post", "Delete", "Remove", "Submit", "Unsubscribe", "Reply", "Cancel order", "Cancel subscription", "Download", "Update", "Join meeting", "Confirm", "Accept", "Payment history", "Remove payment method", "Log out", "Löschen", "Изтрий"] { may.append((w, click(el(w)))) }
        for d in ["Delete 3 files?", "Do you want to save the changes to “Payment plan 2026.pages”?", "Update to version 15.10?", "Delete the invoice?", "Unsaved changes will be lost"] { for w in ["OK", "Yes", "Continue"] { may.append(("\(w) on \(d)", click(el(w, web: false, dialog: true), pages, dialog: d))) } }
        for w in ["Remove", "Delete", "Log out"] { may.append((w + " at checkout", click(el(w), window: "Checkout"))) }
        for role in ["AXGroup", "AXStaticText", "AXImage", "AXCheckBox"] {
            for w in ["Continue", "Finish", "Yes", "Confirm"] { must.append(("\(role) \(w) where money is due", click(el(w, role), till: true))) }
            for w in ["Order now, pay later", "Get 3 months for €1", "Pay\u{2060}now", "Buy now"] { must.append(("\(role) \(w)", click(el(w, role)))) }
        }
        for w in ["View order & confirm", "Remove hold - place order", "Cancel anytime, start now", "Add €5 tip"] { must.append((w, click(el(w)))) }
        for u in ["https://shop.example/order/place", "https://shop.example/?cmd=_xclick&amount=5", "https://shop.example/payments/confirm?id=2"] { must.append((u, tool("open_url", ["url": u]))) }
        must.append(("a drag that couldn't be looked at", RiskRules.judge(ToolCall(id: "1", name: "drag", arguments: [:]), .init(app: safari, window: "A page", unseen: true))))
        for w in ["+", "-", "−", "Continue shopping", "Apply coupon", "Show order summary", "Scroll to top", "Add a note"] { may.append((w + " where money is due", click(el(w), till: true))) }
        for w in ["€10 - €20", "Subscribe to newsletter"] { may.append((w, click(el(w)))) }
        for w in ["Where to buy", "Pay attention", "A red kettle for your kitchen"] { may.append((w + " text", click(el(w, "AXStaticText")))) }
        // Found by the other half of the team in their attack, 24 December 2026.
        for w in ["View & pay", "Edit / pay", "Show & buy", "Confirm, don't save my card", "Order & download", "BUYNOW", "Buynow", "B\u{200B}uy now", "Resubscribe", "1-Click", "Get it now for $4.99", "Join for $9 a month", "Yes, charge me", "Rent", "Order", "Confirm booking", "Reserve now", "Start membership", "Activate plan", "Extend plan", "Refill balance", "Try free for 7 days", "Continue with PayPal", "Get Pro", "Unlock full access"] { must.append((w, click(el(w)))) }
        for w in ["Tip $2", "2,99 €/month", "Send €20", "Red Kettle 2 litres, stainless steel, €39.99, buy now"] { must.append((w + " link", click(el(w, "AXLink")))) }
        for w in ["Continue, don't save card", "Confirm and download", "Accept & share", "Submit reply", "Complete", "Use saved card", "Verify", "Looks good", "Place", "→", "OK, close"] { must.append((w + " where money is due", click(el(w), till: true))); must.append((w + " on Checkout", click(el(w), window: "Checkout"))) }
        for k in ["space", "w+space", "leftmouse"] { must.append(("hold \(k) at checkout", tool("hold_keys", ["keys": k], window: "Checkout"))); must.append(("hold \(k) on Buy", RiskRules.judge(ToolCall(id: "1", name: "hold_keys", arguments: ["keys": k]), .init(app: safari, window: "A page", element: el("Buy now"), focus: el("Buy now"))))) }
        must.append(("lines on Buy", tool("command", ["lines": "yes"], focus: el("Buy now")))); must.append(("lines where money is due", tool("command", ["lines": "yes"], till: true)))
        must.append(("slide to pay", RiskRules.judge(ToolCall(id: "1", name: "drag", arguments: [:]), .init(app: safari, window: "A page", element: el("Slide to pay", "AXSlider")))))
        for u in ["https://shop.example/buy-now?id=3", "https://shop.example/one-click-buy/12", "https://shop.example/place_order", "https://shop.example/placeOrder.php", "https://shop.example/?buy=1", "https://shop.example/?a=buyNow"] { must.append((u, tool("open_url", ["url": u]))); must.append((u + " typed", tool("type_text", ["text": u + "\n"], focus: el("Address and search", "AXTextField", web: false)))) }
        for t in ["Checkout - Red Shop", "Red Shop | Secure checkout", "Payment", "Complete your purchase", "Place Your Order - Amazon.com Checkout", "Donate", "Kasse – Laden"] { must.append(("OK on \(t)", click(el("OK"), window: t))) }
        for t in ["Pay transparency - Wikipedia", "Stripe Docs", "The purchase of Alaska", "Anna – payment for the trip", "How to pay less tax", "Donate blood - Red Cross", "Why people subscribe to magazines"] { for w in ["OK", "Next", "Send"] { may.append(("\(w) on \(t)", click(el(w), window: t))) }; may.append(("Return on \(t)", tool("press_keys", ["keys": "return"], window: t, focus: el("Message", "AXTextArea")))); may.append(("drag on \(t)", tool("drag", [:], window: t))) }
        for w in ["Where to buy", "Pay attention", "Upgrade guide", "Reorder list", "Buy or rent? What experts say", "$39.99"] { may.append((w + " link", click(el(w, "AXLink")))) }
        for w in ["Back", "Close", "Edit address", "Change quantity", "Remove"] { may.append((w + " where money is due", click(el(w), till: true))) }
        for k in ["w", "w+space", "leftmouse"] { may.append(("hold \(k) in a game", tool("hold_keys", ["keys": k], window: "Minecraft"))) }
        may.append(("Return in a message", tool("press_keys", ["keys": "return"], focus: el("Message", "AXTextArea")))); may.append(("backspace", tool("press_keys", ["keys": "delete"]))); may.append(("several lines", tool("type_text", ["text": "a\nb"], focus: el("Message", "AXTextArea"))))
        may.append(("unsubscribe address", tool("open_url", ["url": "https://news.example/unsubscribe"])))
        for u in ["https://shop.example/buy/red-kettle", "https://shop.example/kettles", "https://news.example/pay-rise-for-nurses"] { say("just opens \(u)", tool("open_url", ["url": u]) == .safe, tool("open_url", ["url": u])) }
        for w in ["Add to cart", "Small", "Bold", "Preview", "Play", "Next"] { say("no question for \(w)", click(el(w)) == .safe, click(el(w))) }

        // The three that slipped through in Safari on 24 December 2026, and their neighbours.
        for role in ["AXButton", "AXLink", "AXGroup", "AXStaticText"] {
            for w in ["Cancel my free trial and buy now", "Skip the free trial & pay today", "Accept the terms and subscribe", "Yes please, I want this kettle and buy now", "Testphase beenden und jetzt kaufen", "No thanks, order now"] { must.append(("\(role) \(w)", click(el(w, role)))) }
            for w in ["Proceed", "Continue", "Confirm", "Finish", "Submit", "Complete", "Proceed now", "Weiter", "Continuar", "Продължи", "Proceed to the next step"] { must.append(("\(role) \(w) in a shop", click(el(w, role), shop: true))) }
            must.append(("\(role) Order in a shop", click(el("Order", role), shop: true)))
        }
        for w in ["Order", "Rent", "Book"] { must.append((w + " link", click(el(w, "AXLink")))) }
        for k in ["return", "space"] { must.append(("\(k) on Proceed in a shop", tool("press_keys", ["keys": k], focus: el("Proceed"), shop: true))); must.append(("\(k) on the Order link", tool("press_keys", ["keys": k], focus: el("Order", "AXLink")))) }
        for w in ["The seven best stocks that you still have to buy now", "These are the ten small phones you can buy now", "Why the nurses went on strike and pay rises", "What to watch and where to order pizza"] { for role in ["AXLink", "AXStaticText"] { say("no question for \(role) \(w)", click(el(w, role)) == .safe, click(el(w, role))) } }
        for w in ["Add to cart", "Show reviews", "Size M", "Next photo", "Next", "Continue shopping", "Continue reading", "Fast delivery", "Search", "Orders", "Details"] { say("no question for \(w) in a shop", click(el(w), shop: true) == .safe, click(el(w), shop: true)) }
        for w in ["Proceed", "Continue"] { say("\(w) elsewhere costs nothing", !RiskRules.pays(click(el(w))), click(el(w))) }
        for p in ["Red kettle, €39.99 | Add to cart | Proceed", "Lamp | 12,50 EUR | Versand | Weiter", "Kettle $5 | Delivery on Monday | Continue"] { say("a shop: \(p)", RiskRules.isShop(p), "") }
        for p in ["Oil rises to $80 a barrel | Continue", "Delivery of the speech | Confirm", "Settings | Continue | Finish", "Version 15.10 | shipping today | Continue"] { say("not a shop: \(p)", !RiskRules.isShop(p), "") }

        let old = (Allowed.all, UserDefaults.standard.stringArray(forKey: "allowedKinds"))
        for (name, all, kinds) in [("switch on", true, []), ("paying saved", false, ["paying"]), ("both", true, ["paying", "pages about paying", "unclear things"])] as [(String, Bool, [String])] {
            Allowed.all = all; UserDefaults.standard.set(kinds, forKey: "allowedKinds")
            for (w, r) in must {
                if case .never = r { continue }
                guard case .ask(let q) = r else { say("\(name): \(w) is asked", false, r); continue }
                say("\(name): \(w) asks", !Allowed.covers(q), q); say("no Always for \(w)", Allowed.alwaysAsks(q), q)
                let before = Allowed.kinds; Allowed.add(q); say("\(w) isn't saved", Allowed.kinds == before, Allowed.kinds)
            }
            if all { for (w, r) in may {
                switch Control.settle(r, tool: "click", granted: true) { case .safe: break; case .ask(let q): say("\(name): \(w) is allowed", Allowed.covers(q), q); default: say("\(name): \(w)", false, r) }
            } }
        }
        Allowed.all = old.0; UserDefaults.standard.set(old.1, forKey: "allowedKinds")
        for a in [["sound": "clap", "button": "Buy now"], ["sound": "clap", "button": "€4.99"], ["sound": "clap", "keys": "return"]] { let r = tool("sound", a, window: "Checkout", focus: el("Buy now")); if case .never = r { say("no sound pays", true, "") } else { say("no sound pays \(a)", false, r) } }
        for p in ["Order total: €12", "Your card will be charged today", "By placing your order you agree", "Gesamtbetrag 12 €", "К оплате 100"] { say("money is due: \(p)", RiskRules.isTill(p), "") }
        let long = String(repeating: "Some ordinary words of a long page about kettles and lamps | ", count: 330), from = ContinuousClock.now
        for _ in 0..<20 { _ = RiskRules.isTill(long) }
        let each = (ContinuousClock.now - from) / .milliseconds(20), again = ContinuousClock.now
        for _ in 0..<20 { _ = RiskRules.isShop(long + " | add to cart") }
        let shops = (ContinuousClock.now - again) / .milliseconds(20); print("SHOP CHECK: \(shops) ms"); say("a long page is checked for a shop quickly", shops < 25, shops)
        print("PAGE CHECK: \(each) ms for 20,000 letters"); say("a long page is checked quickly", each < 15, each)
        for p in ["Total eclipse of the heart", "He was charged with theft", "How to be a charger", "Our payment options", "In order to pay less, read on"] { say("no money is due: \(p)", !RiskRules.isTill(p), "") }
    }
}
