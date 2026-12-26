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

        // 25 December 2026: a page Bubble read nothing of. Every place, Return, space and new line may pay there.
        func unread(_ name: String, _ a: [String: String] = [:], _ e: ScreenElement? = nil, focus: ScreenElement? = nil) -> Risk { RiskRules.judge(ToolCall(id: "1", name: name, arguments: a), .init(app: safari, window: "Gallery", element: e, focus: focus, unread: true)) }
        let page = el("Gallery", "AXWebArea")
        for (n, e) in [("nothing", nil), ("the page", page), ("a box", el("", "AXGroup")), ("a picture", el("", "AXImage")), ("a button", el("")), ("the window", el("Gallery", "AXWindow", web: false)), ("something unknown", el("", "AXUnknown", web: false))] as [(String, ScreenElement?)] { must.append(("a click on \(n) of an unread page", unread("click", [:], e))) }
        for f in [nil, page] { for k in ["return", "space", "tab return"] { must.append(("\(k) on an unread page", unread("press_keys", ["keys": k], focus: f))) }; for w in ["a\n", "a b"] { must.append(("typing on an unread page", unread("type_text", ["text": w], focus: f))) } }
        for w in ["Reload this page", "New Tab", "Back"] { let r = unread("click", [:], el(w, web: false)); say("the browser's own \(w) stays free", r == .safe, r) }
        let bar = el("Address and search", "AXTextField", web: false); say("Return in the address bar stays as it is", !RiskRules.pays(unread("press_keys", ["keys": "return"], focus: bar)), "")
        may.append(("letters on an unread page", unread("type_text", ["text": "w"])))
        // Something without a name on a page that was read: what was found out about it decides.
        func found(_ role: String = "AXButton", code: String = "", link: String = "", drawn: String = "") -> Risk { var e = el("", role); e.code = code; e.link = link; e.drawn = drawn; return click(e) }
        for role in ["AXButton", "AXLink", "AXImage", "AXGroup"] {
            for c in ["btn-buy-now", "buyButton", "checkout_button | primary", "icon | paypal-donate", "PlaceOrder"] { must.append(("\(role) in the code: \(c)", found(role, code: c))) }
            for w in ["Buy now", "BUY\nNOW", "€4.99", "Pay with card", "Jetzt kaufen", "Special offer\nSubscribe"] { must.append(("\(role) drawn: \(w)", found(role, drawn: w))) }
            for c in ["btn | flex | order-2", "table-stripe", "play-icon", "payload", "display-none", "menu | nav-toggle"] { let r = found(role, code: c); say("no paying in the code \(c)", !RiskRules.pays(r), r) }
            for w in ["Play", "Next photo", "Menu", "2048", "Score 12"] { let r = found(role, drawn: w); say("no paying drawn: \(w)", !RiskRules.pays(r), r) }
            let r = found(role); say("nothing found stays as it was: \(role)", r == click(el("", role)) && !RiskRules.pays(r), r)
        }
        must.append(("a link to a checkout", found("AXLink", link: "https://shop.example/checkout"))); let plain = found("AXLink", link: "https://news.example/sport"); say("a link to the news", !RiskRules.pays(plain), plain)
        for (w, h, yes) in [(40.0, 40.0, true), (300, 60, true), (900, 600, false), (4, 4, false)] { say("size \(w)x\(h)", Nameless.isButtonSized(CGRect(x: 0, y: 0, width: w, height: h)) == yes, "") }
        say("a name counts as read", Nameless.isRead(el("Photos", "AXStaticText")), ""); for e in [page, el(""), el("Back", web: false)] { say("not read: \(e.role) \(e.label)", !Nameless.isRead(e), "") }

        // A field or button that has the keyboard and is known: something of the page was read after all.
        do { let r = unread("press_keys", ["keys": "return"], focus: el("Search", "AXTextField")); say("Return in a known field stays as it is", !RiskRules.pays(r), r) }
        // The question says in plain words what isn't known.
        func says(_ r: Risk, _ q: String) { say("asks: \(q)", r == .ask(q), r) }
        says(unread("click", [:], page), "Click a spot on “Gallery”? Bubble can't read this page. This may cost money.")
        says(unread("press_keys", ["keys": "return"], focus: page), "Press Return in Safari? Bubble can't tell which button is active. This may cost money.")
        says(found("AXImage", drawn: "Buy now"), "Click a picture without a name on “A page”? It looks like it is for buying. This may cost money.")
        // A shop that was read: what has no name there may be the picture that buys. Names go through as before.
        let lamps = RiskRules.isShop("Lamp 24.99 EUR | Add to cart"); say("the lamp page is a shop", lamps, "")
        for role in ["AXButton", "AXImage"] { must.append(("the picture button beside the lamp: \(role)", click(el("", role), window: "Lamps", shop: lamps))) }
        says(click(el("", "AXImage"), window: "Lamps", shop: lamps), "Click a picture without a name on “Lamps”? Bubble can't tell what it does. This may cost money.")
        do { let r = click(el("Add to cart"), window: "Lamps", shop: lamps); say("Add to cart beside the lamp", r == .safe, r) }
        must.append(("nothing in a shop", click(nil, shop: true)))
        for role in ["AXButton", "AXLink", "AXImage", "AXGroup", "AXWebArea"] { must.append(("\(role) without a name in a shop", click(el("", role), shop: true))) }
        for k in ["return", "space", "tab return"] { must.append(("\(k) somewhere in a shop", tool("press_keys", ["keys": k], shop: true))) }
        must.append(("a line somewhere in a shop", tool("type_text", ["text": "a\n"], shop: true)))
        for (w, f) in [("Search", "AXTextField"), ("Address and search", "AXTextField")] { let r = tool("press_keys", ["keys": "return"], focus: el(w, f, web: w == "Search"), shop: true); say("Return in \(w) of a shop", !RiskRules.pays(r), r) }

        for f in ["AXTextField", "AXSearchField", "AXComboBox"] {
            let e = el("Search lamps", f)
            for (n, r) in [("by the keyboard", tool("type_text", ["text": "red lamp"], focus: e, shop: true)), ("by its number", RiskRules.judge(ToolCall(id: "1", name: "type_text", arguments: ["text": "red lamp"]), .init(app: safari, window: "Lamps", element: e, shop: true)))] { say("red lamp in a shop's \(f) \(n)", r == .safe, r) }
            for r in [tool("press_keys", ["keys": "return"], focus: e, shop: true), tool("press_keys", ["keys": "space"], focus: e, shop: true), tool("type_text", ["text": "red lamp\n"], focus: e, shop: true)] { say("Return, space or a line in a shop's \(f)", !RiskRules.pays(r), r) }
        }

        // Found by the other half of the team in their attack, 25 December 2026.
        for u in ["https://www.paypal.com/checkoutnow?token=1", "https://buy.stripe.com/abc", "https://checkout.stripe.com/c/pay/x", "https://pay.google.com/x", "https://paypal.me/anna", "https://shop.example/buy/1", "https://shop.example/subscribe", "https://shop.example/kasse", "https://shop.example/buy-now", "https://shop.example/en/checkout/step-2"] { must.append(("a nameless link to \(u)", found("AXLink", link: u))) }
        for u in ["https://news.example/blog/checkout-design", "https://news.example/blog/how-to-buy-a-lamp", "https://news.example/pay-rise-for-nurses", "https://shop.example/lamps/red", "https://buyers.example/", "https://github.com/anna/payments-demo"] { let r = found("AXLink", link: u); say("a nameless link to \(u) costs nothing", !RiskRules.pays(r), r) }
        for c in ["gpay-button", "one-click", "preorder", "upgradeBtn", "buybtn", "buyButton2", "checkoutBtn"] { must.append(("in the code: \(c)", found(code: c))) }
        do { var e = el(""); e.drawn = "Buy"; for k in ["return", "space"] { must.append(("\(k) on a picture that says Buy", tool("press_keys", ["keys": k], focus: e))) }; for w in ["\n", " ", "a b"] { must.append(("typing on a picture that says Buy", tool("type_text", ["text": w], focus: e))) } }
        for (a, b, c) in [("", "", ""), ("x", "", "x"), ("", "buy", "buy"), ("buy", "x", "x | buy"), ("buy", "buy", "buy"), ("x | buy", "buy", "x | buy")] { say("clues only grow", Nameless.joined(a, b) == c, Nameless.joined(a, b)) }
        // The same button drawn or named anew: found by the team in the evening of 25 December 2026.
        for (words, age, again) in [("Next", 1.0, false), ("Next", 2.5, true), ("Next", 60, true), ("", 5, true), ("Buy now", 5, false), ("Buy now", 100, false), ("Hills\nPay 9.99 €", 60, false)] {
            var e = el(""); e.drawn = words
            say("looks again at “\(words)” after \(age) s", Nameless.looksAgain(after: age, e, .init(app: safari, window: "Gallery")) == again, "")
        }
        for (old, kept) in [("next-button | menu", ""), ("next | buy-now", "buy-now"), ("", "")] { say("kept of “\(old)”", Nameless.paying(old) == kept, Nameless.paying(old)) }

        // A name in the code or a tooltip is no name where something is sold, money is due or the page is unread. 25 December 2026, second round.
        let web = ["AXButton", "AXLink", "AXImage", "AXGroup", "AXCell", "AXHeading"]
        for h in ["icon7", "Photo of a lamp", "btn-submit", "u_0_a3", "next-step-btn", "cart-submit", "css-1x2y"] {
            for role in web {
                must.append(("\(role) with only “\(h)” in a shop", click(el("", role, hint: h), window: "Lamps", shop: true)))
                must.append(("\(role) with only “\(h)” where money is due", click(el("", role, hint: h), till: true)))
            }
            for k in ["return", "space"] { must.append(("\(k) on “\(h)” in a shop", tool("press_keys", ["keys": k], focus: el("", hint: h), shop: true))) }
            do { let r = click(el("", hint: h)); say("“\(h)” outside a shop asks nothing about paying", !RiskRules.pays(r), r) }
        }
        for role in ["AXCell", "AXHeading"] { must.append(("\(role) without a name in a shop", click(el("", role), shop: true))) }
        must.append(("a letter from an icon font in a shop", click(el("\u{F07A}"), shop: true)))
        for h in ["search", "menuButton", "nav-menu-toggle", "heart icon", "cart-icon", "Next picture", "close", "Back", "wishlist-btn", "Share"] { let r = click(el("", hint: h), shop: true); say("the \(h) icon in a shop costs nothing", !RiskRules.pays(r), r) }
        // Third round.
        for h in ["next", "next-button", "page-next", "nextBtn"] { must.append(("“\(h)” in a shop", click(el("", hint: h), shop: true))) }
        for h in ["placeYourOrder1", "btn-order", "order-button", "orderBtn"] { must.append(("in the code: \(h)", found(code: h))) }
        for c in ["btn | order-2", "btn | flex | order-1", "reorder-handle", "border"] { let r = found(code: c); say("only a layout: \(c)", !RiskRules.pays(r), r) }
        for h in ["cart-icon-bubble", "minicart", "cart-drawer-toggle", "hamburger", "burger-menu", "search-submit", "searchsubmit", "ModalClose", "slick-next", "swiper-button-next", "quantity-plus"] { let r = click(el("", hint: h), shop: true); say("the id \(h) in a shop costs nothing", !RiskRules.pays(r), r) }
        func classed(_ code: String, hint: String = "", till: Bool = false, shop: Bool = true) -> Risk { var e = el("", hint: hint); e.code = code; return click(e, till: till, shop: shop) }
        for c in ["icon-search", "btn | icon-menu", "wishlist", "header__icon | cart-icon", "slick-next | slick-arrow", "btn | modal-close"] { let r = classed(c); say("the class \(c) in a shop costs nothing", !RiskRules.pays(r), r) }
        for c in ["btn", "btn | btn-info", "cart", "btn | cart", "css-1x2y", "icon-close | cart-submit", "icon-search | place-it", "next"] { must.append(("the class \(c) in a shop", classed(c))) }
        must.append(("an id that submits beside a harmless class", classed("cart-icon", hint: "cart-submit"))); must.append(("a harmless class where money is due", classed("icon-close", till: true, shop: false)))
        for w in ["Search", "Menu", "Favourites", "Cart", "Close"] { for role in ["AXButton", "AXLink", "AXImage"] { let r = click(el(w, role, hint: "icon7"), shop: true); say("\(role) \(w) in a shop asks nothing", r == .safe, r) } }
        for role in ["AXRadioButton", "AXPopUpButton", "AXSlider"] { let r = click(el("", role), shop: true); say("\(role) only chooses", !RiskRules.pays(r), r) }
        must.append(("the next step where money is due", click(el("", hint: "next"), till: true)))
        func drag(_ e: ScreenElement?, shop: Bool) -> Risk { RiskRules.judge(ToolCall(id: "1", name: "drag", arguments: [:]), .init(app: safari, window: "Lamps", element: e, shop: shop)) }
        for role in ["AXButton", "AXImage", "AXGroup"] { must.append(("a drag from \(role) without a name in a shop", drag(el("", role), shop: true))); must.append(("a drag from \(role) “icon7” in a shop", drag(el("", role, hint: "icon7"), shop: true))) }
        must.append(("play in a shop", tool("play", [:], shop: true)))
        for (n, r) in [("the price slider in a shop", drag(el("Price", "AXSlider"), shop: true)), ("a picture elsewhere", drag(el("", "AXImage"), shop: false)), ("play elsewhere", tool("play", [:]))] { say("no paying for \(n)", !RiskRules.pays(r), r) }
        for h in ["icon7", "Photo of a lamp", "btn-submit"] { for role in web { must.append(("\(role) with only “\(h)” on an unread page", unread("click", [:], el("", role, hint: h)))) }; for k in ["return", "space"] { must.append(("\(k) on “\(h)” on an unread page", unread("press_keys", ["keys": k], focus: el("", hint: h)))) } }

        // The price lies below the visible part, or wasn't read at all.
        do {
            var price = el("Lamp 24.99 EUR", "AXStaticText"); price.offscreen = .below
            let page = [el("Red lamp", "AXHeading"), el("Free delivery", "AXStaticText"), price]
            say("a price below the edge makes a shop", RiskRules.isShop(RiskRules.shopText(page)), ""); say("without it there is none", !RiskRules.isShop(RiskRules.shopText(Array(page.prefix(2)))), "")
            var above = el(String(repeating: "Words of a long page. ", count: 1000), "AXStaticText"); above.offscreen = .above
            let long = [above, el("Lamp 24.99 EUR", "AXStaticText"), el("Free delivery", "AXStaticText")]
            say("a long page above doesn't hide the price on the screen", above.label.count > 20_000 && RiskRules.isShop(long), ""); say("nor make a shop", !RiskRules.isShop([above]), "")
            say("a price below the edge still makes a shop", RiskRules.isShop(page), "")
            say("the browser's own buttons don't count", RiskRules.shopText([el("Add to cart", web: false)]).isEmpty, "")
        }
        do {
            var shops = Shops()
            for (now, page, want) in [(false, "1|lamp", false), (true, "1|lamp", true), (false, "1|lamp", true), (false, "1|news", false), (false, nil, false), (true, nil, true), (false, "2|lamp", false)] as [(Bool, String?, Bool)] { say("remembers the shop: \(now) \(page ?? "nil")", shops.isShop(now: now, page: page) == want, "") }
        }
        // Slide to pay.
        func slide(_ e: ScreenElement, window: String = "A page", till: Bool = false, shop: Bool = false, unread: Bool = false) -> Risk { RiskRules.judge(ToolCall(id: "1", name: "drag", arguments: [:]), .init(app: safari, window: window, element: e, till: till, shop: shop, unread: unread)) }
        for role in ["AXSlider", "AXButton", "AXGroup", "AXImage"] {
            for w in ["Slide to pay", "Swipe to buy", "Slide to place your order"] { must.append(("\(role) “\(w)”", slide(el(w, role)))) }
            for h in ["", "handle7"] { let e = el("", role, hint: h); must.append(("a \(role) “\(h)” to slide in a shop", slide(e, shop: true))); must.append(("a \(role) “\(h)” to slide where money is due", slide(e, till: true))); must.append(("a \(role) “\(h)” to slide on an unread page", slide(e, unread: true))) }
        }
        for w in ["Slide to confirm", "Slide to confirm the price"] { must.append(("“\(w)” where money is due", slide(el(w, "AXSlider"), till: true))) }
        for w in ["Slider", "Progress", "Level", "Price", "Price slider", "From the picture to the price"] { must.append(("a slider called only “\(w)” where money is due", slide(el(w, "AXSlider"), till: true))); must.append(("a slider called only “\(w)” at checkout", slide(el(w, "AXSlider"), window: "Checkout"))) }
        do { let r = slide(el("Price", "AXSlider"), shop: true); say("a slider called Price in a shop costs nothing", !RiskRules.pays(r), r) }
        for w in ["Slider", "Progress", "Level"] { must.append(("a slider called only “\(w)” on an unread page", slide(el(w, "AXSlider"), unread: true))) }
        for w in ["Slider", "Slider handle", "Progress", "Level"] { must.append(("a slider called only “\(w)” in a shop", slide(el(w, "AXSlider"), shop: true))) }
        for w in ["Volume", "Price range", "Maximum price", "Picture zoom", "Zoom"] { for r in [slide(el(w, "AXSlider")), slide(el(w, "AXSlider"), shop: true), slide(el(w, "AXSlider"), till: true), slide(el(w, "AXSlider"), window: "Shopping cart - Lamps", shop: true)] { say("the slider \(w) asks nothing", Control.settle(r, tool: "drag", granted: true) == .safe, r) } }
        for p in ["Red lamp | Add to cart", "Lampe | In den Warenkorb"] { say("a shop without a price: \(p)", RiskRules.isShop(p), "") }
        for p in ["Your cart is empty", "Delivery of the speech | Read more", "How a shopping cart works"] { say("no shop: \(p)", !RiskRules.isShop(p), "") }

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

extension Rules {
    /// “Not read” is not “nothing there”: found in a trial on 25 December 2026. The eyes are slow or fail on purpose here.
    static func unreadable(_ say: (String, Bool, Any) -> Void) async {
        let safari = FrontApp(pid: 1, name: "Safari", bundle: "com.apple.Safari")
        final class Seen { var pictures: [TimeInterval] = [], codes: [TimeInterval] = [] }
        func button(_ x: Double = 0, size: CGSize = .init(width: 90, height: 40), hint: String = "", id: Int32 = 1) -> ScreenElement {
            var e = ScreenElement(ref: AXUIElementCreateApplication(id)); e.role = "AXButton"; e.inWeb = true; e.hint = hint
            e.frame = CGRect(origin: CGPoint(x: x, y: 10), size: size); return e
        }
        /// `words` answers the first and the second try, `code` too. Nil and false are “not read”.
        func eyes(_ words: [String?], code: [Bool] = [true], names: String = "", allowed: Bool = true, _ seen: Seen = Seen()) -> Nameless {
            Nameless(.init(code: { _, time in seen.codes.append(time); return (names, "", code[min(seen.codes.count, code.count) - 1]) },
                           words: { _, _, time, _ in seen.pictures.append(time); return words[min(seen.pictures.count, words.count) - 1] }, allowed: { allowed }))
        }
        func judge(_ n: Nameless, _ e: ScreenElement, _ name: String = "click", _ a: [String: String] = [:], window: String = "Gallery") -> Risk {
            RiskRules.judge(ToolCall(id: "1", name: name, arguments: a), n.clued(.init(app: safari, window: window, element: ["click", "drag"].contains(name) || a["keys"] == "leftmouse" ? e : nil, focus: e)))
        }
        let question = Risk.ask("Click a button without a name on “Gallery”? Bubble couldn't read what this button is. This may cost money.")
        for (name, words, code, names, asks) in [
            ("picture too slow or failing twice", [nil, nil], [true], "", true), ("picture empty", [""], [true], "", false), ("picture says Next", ["Next"], [true], "", false),
            ("picture too slow once, then nothing there", [nil, ""], [true], "", false), ("code too late twice", [""], [false, false], "", true),
            ("code too late, though the picture says Next", ["Next"], [false, false], "", true), ("code too late once, then read", [""], [false, true], "", false),
            ("both not read", [nil, nil], [false, false], "", true), ("half the code read, nothing in it about paying", [""], [false, false], "icon7", true)] as [(String, [String?], [Bool], String, Bool)] {
            let n = eyes(words, code: code, names: names), e = button(); _ = await n.look(at: e, safari, nil, halted: { false })
            let r = judge(n, e); say("\(name): \(asks ? "asks" : "no question")", asks ? r == question : !RiskRules.pays(r), r)
            say("\(name): judged the same again", judge(n, e) == r, "")
        }
        // Found elsewhere: the question says what was found.
        for (name, words, code, names) in [("too slow, then Buy", [nil, "Buy now"], [true], ""), ("picture failing, the code says buy", [nil, nil], [true], "buy-now"), ("code too late, the picture says Buy", ["Buy now"], [false, false], "")] as [(String, [String?], [Bool], String)] {
            let n = eyes(words, code: code, names: names), e = button(); _ = await n.look(at: e, safari, nil, halted: { false })
            say(name, judge(n, e) == .ask("Click a button without a name on “Gallery”? It looks like it is for buying. This may cost money."), judge(n, e))
        }
        // The times, and only two tries.
        do {
            let seen = Seen(), n = eyes([nil], code: [false], seen), e = button(); _ = await n.look(at: e, safari, nil, halted: { false })
            say("0.3 s, then 1 s for the picture", seen.pictures == [0.3, 1], seen.pictures); say("0.15 s, then 0.5 s for the code", seen.codes == [0.15, 0.5], seen.codes)
            let again = await n.look(at: e, safari, nil, halted: { false }); say("a second press at once is not looked at again, and still asks", !again && seen.pictures.count == 2 && judge(n, e) == question, seen.pictures)
        }
        // “Allow everything” never covers it, on any way that presses it.
        do {
            let n = eyes([nil]), e = button(); _ = await n.look(at: e, safari, nil, halted: { false })
            for (tool, a) in [("click", [:]), ("press_keys", ["keys": "return"]), ("press_keys", ["keys": "space"]), ("type_text", ["text": "a b"]), ("type_text", ["text": "a\n"]), ("hold_keys", ["keys": "leftmouse"]), ("hold_keys", ["keys": "space"]), ("command", ["lines": "/help"]), ("drag", [:])] {
                let r = judge(n, e, tool, a); var q = ""; if case .ask(let s) = r { q = s }
                say("not read: \(tool) \(a) always asks", RiskRules.pays(r) && Allowed.alwaysAsks(q), r)
            }
            say("of several the one that wasn't read is asked about", n.worst([button(300, id: 2), e], safari).map { n.isUnread($0) } == true, ""); say("another button isn't", !RiskRules.pays(judge(n, button(300, id: 2))), "")
            // Never softer than before: what Bubble never does stays refused.
            let bank = button(hint: "Transfer money"); say("never stays never", { if case .never = judge(n, bank) { true } else { false } }(), judge(n, bank))
        }
        // A button that moves or grows. `spots` is where it lies each time it is looked up; `follow` is what every press goes through.
        func moving(_ n: Nameless, _ spots: [Double]) async -> ScreenElement {
            var at = 0
            func now() -> ScreenElement { defer { at += 1 }; return button(spots[min(at, spots.count - 1)]) }
            return await n.follow(now(), safari, nil, halted: { false }, element: { $0 }, again: { now() })
        }
        do {
            let seen = Seen(), n = eyes(["", "Buy now"], seen), e = await moving(n, [0, 9]); let r = judge(n, e)
            say("moved after the look: looked at once more, where it is now", e.frame.minX == 9 && RiskRules.pays(r) && seen.pictures.count == 2, r)
        }
        do { let seen = Seen(), n = eyes([""], seen), e = await moving(n, [0, 9]); say("moved once, nothing there: no question", !RiskRules.pays(judge(n, e)) && seen.pictures.count == 2, judge(n, e)) }
        do { let seen = Seen(), n = eyes([""], seen), e = await moving(n, [0]); say("stands still: looked at once", !RiskRules.pays(judge(n, e)) && seen.pictures.count == 1, seen.pictures) }
        do {
            let seen = Seen(), n = eyes([""], seen), e = await moving(n, [0, 5, 10, 15]); let r = judge(n, e)
            say("keeps moving: asks, after two looks", r == question && seen.pictures.count == 2, r)
            say("and the yes counts wherever it is by then", judge(n, button(77)) == r, judge(n, button(77)))
            let later = await moving(n, [20, 25, 30, 35]); say("pressed after the yes: the same question, no loop", judge(n, later) == r && seen.pictures.count == 2, judge(n, later))
        }
        do {
            let seen = Seen(), n = eyes(["Buy now"], seen), e = await moving(n, [0, 5, 10]); let r = judge(n, e)
            say("a pulsing button that says Buy asks", RiskRules.pays(r), r); let later = await moving(n, [15, 20, 25])
            say("and after the yes it is still that question, without another look", judge(n, later) == r && seen.pictures.count == 1, judge(n, later))
            let grown = button(3, size: .init(width: 99, height: 44)); say("also when it has grown", judge(n, grown) == r, judge(n, grown))
        }
        do {
            // Another one slides in under the place that was looked at.
            let n = eyes(["", "Buy now"]); var at = 0; func now() -> ScreenElement { defer { at += 1 }; return button(id: at == 0 ? 1 : 2) }
            let e = await n.follow(now(), safari, nil, halted: { false }, element: { $0 }, again: { now() }); say("another one at the same place is looked at itself", RiskRules.pays(judge(n, e)), judge(n, e))
        }
        do {
            // Bubble's own press turns “Next” into “Buy now”. The old look is worth nothing then, however short ago it was.
            let seen = Seen(), n = eyes(["Next", "Buy now"], seen), e = await moving(n, [0]); say("Next asks nothing", !RiskRules.pays(judge(n, e)), judge(n, e))
            n.pressed(); let again = await moving(n, [0]); say("after its own press it is looked at anew at once", RiskRules.pays(judge(n, again)) && seen.pictures.count == 2, judge(n, again))
        }
        // Several places in one call: three, of which two can't be read.
        do {
            let all = [button(id: 1), button(200, id: 2), button(400, id: 3)]
            let n = Nameless(.init(code: { _, _ in ("", "", true) }, words: { f, _, _, _ in f.minX == 0 ? "" : nil }, allowed: { true }))
            func together() -> Risk { RiskRules.together(all.map { judge(n, $0) }) }
            await n.lookAll(all.map { e in { e } }, safari, nil, until: ProcessInfo.processInfo.systemUptime + 8, halted: { false })
            say("of three places the two that can't be read are known at once", all.map(n.isUnread) == [false, true, true], all.map(n.isUnread))
            let first = together(); var q = ""; if case .ask(let s) = first { q = s }
            say("one question, about the first of them", first == question && Allowed.alwaysAsks(q), first)
            for e in all { _ = await n.look(at: e, safari, nil, halted: { false }) }
            say("looked at again after the yes: the same question, so nothing comes up between two clicks", together() == first, together())
            let late = Nameless(.init(code: { _, _ in ("", "", true) }, words: { _, _, _, _ in "" }, allowed: { true })); await late.lookAll(all.map { e in { e } }, safari, nil, until: 0, halted: { false })
            say("no time left: all three are asked about", all.allSatisfy(late.isUnread), "")
        }
        // One yes, one press that may cost money.
        do {
            let buy = Risk.ask("Buy? " + RiskRules.costs), pay = Risk.ask("Pay? " + RiskRules.costs)
            say("a question names only the first one that may cost money", RiskRules.together([.safe, .ask("Send?"), buy, pay, buy]) == .ask("Send? Buy? " + RiskRules.costs), "")
            func agreed(_ now: [String], _ was: [String]) -> [Bool] { let w = Agreed.places(was); return now.enumerated().map { Agreed.refuses(place: $1, was: w[$0]) == nil } }
            say("two places, the first not readable, the second says Buy now: one yes presses only the first", agreed(["pay|a", "pay|b"], ["pay|a", "pay|b"]) == [true, false], "")
            say("the second was judged unlooked and turns out to be Buy now", agreed(["pay|a", "pay|b"], ["pay|a", "ask|b"]) == [true, false] && agreed(["pay|b"], ["-|b"]) == [false], "")
            say("the same place twice counts as two", agreed(["pay|a", "pay|a"], ["pay|a", "pay|a"]) == [true, false], "")
            say("harmless ones in between go through", agreed(["pay|a", "ask|c"], ["pay|a", "ask|c"]) == [true, true], "")
            say("another button at that place doesn't", agreed(["pay|x"], ["pay|a"]) == [false], "")
            say("the first one turned out harmless: the yes doesn't move on to the second", Agreed.refuses(place: "pay|b", was: Agreed.places(["pay|a", "pay|b"])[1]) != nil && Agreed.isLater(1, Agreed.places(["pay|a", "pay|b"]).joined(separator: "\n")), "")
            // Keys: Return on one button, Tab, Return on another.
            let n = eyes(["Buy now"]), e = button(); _ = await n.look(at: e, safari, nil, halted: { false })
            let s = n.clued(.init(app: safari, window: "Gallery", focus: e)), all = RiskRules.presses("return tab return", s), named = RiskRules.paying(all)
            say("the yes to “return tab return” is for the first Return", named == 0 && RiskRules.pays(all[0]), all)
            say("so the second Return needs its own", Agreed.refuses(key: 0, named: named, "Return") == nil && Agreed.refuses(key: 2, named: named, "Return")?.contains("Press Return on its own") == true, "")
            say("“return return” counts as two", Agreed.refuses(key: 1, named: RiskRules.paying(RiskRules.presses("return return", s)), "Return") != nil, "")
            say("nothing about paying was asked: no key may pay", Agreed.refuses(key: 0, named: nil, "Return") != nil, "")
            for (text, field, times) in [("a\nb\n", false, 2), ("a b", false, 1), ("a b c\n", true, 1), ("word", false, 0)] { say("“\(text)” presses \(times) times", Agreed.pushes(text, field: field) == times, Agreed.pushes(text, field: field)) }
            say("two of three would have to be asked about", n.paying([e, button(id: 5), e], safari) == 2, "")
        }
        // The yes counts for what was there when the question was asked. Through the hands themselves: ask, something changes, yes, press.
        do {
            let hands = MacHands(), can = Control.shared.always
            Control.shared.always = true; defer { Control.shared.always = can }
            var links: [CFHashCode: (link: String, id: String)] = [:]
            hands.marks = { links[CFHash($0.ref)] ?? ("", "") }
            func thing(_ id: Int32, _ label: String = "", x: Double = 0, unread: Bool = true, size: CGSize = .init(width: 90, height: 40)) -> ScreenElement {
                var e = button(x, size: size, id: id); e.label = label; e.unread = label.isEmpty && unread; return e
            }
            func scene(_ e: ScreenElement, keys: Bool = false) -> RiskRules.Scene { keys ? .init(app: safari, window: "Shop", focus: e) : .init(app: safari, window: "Shop", element: e) }
            var count = 0
            /// What `then` does happens while the question is up. Gives back which places would be pressed.
            func places(_ before: [ScreenElement], _ after: [ScreenElement], then: () -> Void = {}) -> (same: Bool, pressed: [Bool]) {
                count += 1
                let c = ToolCall(id: "yes\(count)", name: "click", arguments: ["at": "1,1"])
                func spot(_ e: ScreenElement) -> MacHands.Spot { .init(at: .init(x: 5, y: 5), window: AXUIElementCreateSystemWide(), title: "Shop", element: e) }
                func judge(_ all: [ScreenElement]) -> Risk {
                    let rules = all.map { RiskRules.judge(c, scene($0)) }
                    return hands.remember(c, RiskRules.together(rules), Agreed.places(zip(all, rules).map { hands.target(spot($0), scene($0), $1) }).joined(separator: "\n"))
                }
                let asked = judge(before); then(); let again = judge(after)
                return (asked == again, after.enumerated().map { hands.refuse(c, scene($1), spot: ($0, hands.target(spot($1), scene($1), RiskRules.judge(c, scene($1))))) == nil })
            }
            func single(_ name: String, _ a: [String: String], _ before: ScreenElement, _ after: ScreenElement, then: () -> Void = {}) -> (same: Bool, pressed: Bool) {
                count += 1
                let c = ToolCall(id: "yes\(count)", name: name, arguments: a), keys = name != "click"
                func judge(_ e: ScreenElement) -> Risk { hands.remember(c, RiskRules.judge(c, scene(e, keys: keys)), hands.target(scene(e, keys: keys)) + (name == "press_keys" ? "\n0" : "")) }
                let asked = judge(before); then(); let again = judge(after)
                let combo = name == "press_keys" ? KeyCombo.parse(a["keys"]!)!.first : nil
                // For keys the loop itself compares the first one, with the same function.
                let still = combo == nil || hands.agreed(c, scene(after, keys: true))
                return (asked == again, hands.refuse(c, scene(after, keys: keys), combo: combo) == nil && still)
            }
            var r = places([thing(11)], [thing(11)])
            say("nothing changed: the yes counts", r.same && r.pressed == [true], r)
            r = places([thing(11)], [thing(12)])
            say("another button without a name lies there after the yes: refused, though the question reads the same", r.same && r.pressed == [false], r)
            r = places([thing(11, "Buy now")], [thing(12, "Buy now")])
            say("another “Buy now” lies there after the yes: refused", r.same && r.pressed == [false], r)
            r = places([thing(11, "Buy now")], [thing(11, "Buy now", x: 6)])
            say("the same “Buy now” moved a little: pressed", r.same && r.pressed == [true], r)
            r = places([thing(11)], [thing(11, x: 6, size: .init(width: 96, height: 44))])
            say("the same one without a name moved and grew: pressed", r.same && r.pressed == [true], r)
            r = places([thing(11), thing(12)], [thing(11, unread: false), thing(12)])
            say("the first turned harmless while the question was up: the second isn't pressed", r.same && r.pressed[1] == false, r)
            let big = CGSize(width: 900, height: 700)
            r = places([thing(11, "Buy now", size: big)], [thing(11, "Buy now", x: 300, size: big)])
            say("in something large the place matters", r.same && r.pressed == [false], r)
            for (name, a, label) in [("click", ["element": "1"], ""), ("click", ["element": "1"], "Buy now"), ("press_keys", ["keys": "return"], ""), ("press_keys", ["keys": "return"], "Buy now"), ("type_text", ["text": "\n"], "")] {
                let what = "\(name) on \(label.isEmpty ? "something without a name" : label)"
                var s = single(name, a, thing(11, label), thing(11, label, x: 6)); say("\(what): moved a little, pressed", s.same && s.pressed, s)
                s = single(name, a, thing(11, label), thing(12, label)); say("\(what): another one, refused", s.same && !s.pressed, s)
                // The page made another button out of the same thing.
                for (how, one, two, ok) in [("the link changed", ("https://a.example/1", ""), ("https://a.example/2", ""), false), ("the id changed", ("", "size"), ("", "order"), false),
                                            ("known only once", ("https://a.example/1", "size"), ("", ""), true), ("known only at the press", ("", ""), ("https://a.example/1", "size"), true)] {
                    let h = CFHash(thing(11).ref); links[h] = one
                    s = single(name, a, thing(11, label), thing(11, label), then: { links[h] = two }); links = [:]
                    say("\(what): \(how), \(ok ? "pressed" : "refused")", s.same && s.pressed == ok, s)
                }
            }
            // Several keys, one after the other, as the hands press them. `focus`: what has the keyboard before each key.
            func press(_ keys: String, shop: Bool = true, asked: ScreenElement, _ focus: [ScreenElement]) -> (risk: Risk, pressed: Int, said: String) {
                count += 1
                func scene(_ e: ScreenElement) -> RiskRules.Scene { .init(app: safari, window: "Shop", focus: e, till: shop) }
                let c = ToolCall(id: "yes\(count)", name: "press_keys", arguments: ["keys": keys]), risk = hands.keys(c, scene(asked))
                _ = hands.keys(c, scene(focus[0]))   // once more after the yes
                for (i, k) in KeyCombo.parse(keys)!.enumerated() {
                    let s = scene(focus[i])
                    if let no = hands.refuse(c, s, combo: k, key: i) { return (risk, i, no) }
                    if i == 0, !hands.agreed(c, s) { return (risk, i, "the active field changed") }
                }
                return (risk, focus.count, "")
            }
            let calm = thing(21, "Read more"), buy = thing(22, "Buy now"), other = thing(23, "Buy now"), delete = thing(24, "Delete"), next = thing(25, "Next")
            var k = press("return", asked: buy, [buy])
            say("Return alone still pays after its yes", RiskRules.pays(k.risk) && k.pressed == 1, k)
            k = press("return", asked: buy, [other])
            say("Return with another “Buy now” in its place: refused", k.pressed == 0, k)
            k = press("tab return", asked: calm, [calm, buy])
            say("Tab, Return on “Buy now”: Tab is pressed, Return isn't, and nobody was asked about paying in vain", !RiskRules.pays(k.risk) && k.pressed == 1, k)
            k = press("tab return", shop: false, asked: calm, [calm, buy])
            say("the same on a page that shows no sign of a shop", !RiskRules.pays(k.risk) && k.pressed == 1, k)
            k = press("tab return", asked: buy, [buy, other])
            say("Tab from one “Buy now” to another, Return: not pressed", k.pressed == 1, k)
            k = press("return tab return", asked: buy, [buy, buy, other])
            say("Return, Tab, Return: one yes pays once", RiskRules.pays(k.risk) && k.pressed == 2, k)
            k = press("space tab return", asked: delete, [delete, delete, next])
            say("a yes to deleting covers nothing after the key that could pay", !RiskRules.pays(k.risk) || k.pressed <= 1, k)
            // Nothing here can pay: as before.
            func plain(_ e: ScreenElement) -> RiskRules.Scene { var e = e; e.inWeb = false; return .init(app: FrontApp(pid: 2, name: "Pages", bundle: "com.apple.iWork.Pages"), window: "Letter", focus: e) }
            for (keys, first, then, all) in [("tab return", delete, next, true), ("tab return", delete, next, false), ("tab tab", calm, next, true)] {
                count += 1
                let c = ToolCall(id: "yes\(count)", name: "press_keys", arguments: ["keys": keys]), risk = hands.keys(c, plain(first))
                let now = all ? first : next, list = KeyCombo.parse(keys)!
                let one = hands.refuse(c, plain(now), combo: list[0], key: 0) == nil && hands.agreed(c, plain(now)), two = hands.refuse(c, plain(then), combo: list[1], key: 1) == nil
                say("“\(keys)” where nothing pays\(all ? "" : ", with the keyboard elsewhere after the question")", risk == RiskRules.judge(c, plain(first)) && one == all && two, (risk, one, two))
            }
            let game = FrontApp(pid: 3, name: "Minecraft", bundle: "com.mojang.minecraft")
            for (keys, app, no) in [("tab+space", safari, true), ("Space, Tab", safari, true), ("tab return", safari, true), ("tab+enter", safari, true), ("w+space", safari, false), ("tab", safari, false), ("tab+space", game, false)] {
                let said = Agreed.refuses(held: keys, in: app)
                say("holding “\(keys)” in \(app.name): \(no ? "refused" : "as before")", (said != nil) == no && (!no || said!.contains("one after the other with press_keys")), said ?? "")
            }
            say("a line break in a name doesn't count as another place", hands.target(scene(thing(11, "Buy\nnow"))).contains("\n") == false, "")
            say("after a key that paid the next one waits, unless it is harmless", Agreed.refuses(afterPaying: .ask("Press Return?"), "Return") != nil && Agreed.refuses(afterPaying: .safe, "Space") == nil, "")
        }
        // What lies under Bubble's own window is refused before anybody is asked, and a line may not even cross it.
        do {
            let hands = MacHands(), model = BubbleModel()
            model.screenSize = CGSize(width: 1400, height: 900)
            hands.covers = { model.isInteractive($0) }
            let c = ToolCall(id: "under", name: "click", arguments: ["at": "1,1"]), s = RiskRules.Scene(app: safari, window: "Shop", element: button())
            func judged(_ p: CGPoint) -> Risk { hands.judge(.init(at: p, window: AXUIElementCreateSystemWide(), title: "Shop", element: button()), c, s).0 }
            func never(_ r: Risk) -> Bool { if case .never(let why) = r { return why.contains("own window") }; return false }
            model.isOpen = true; model.openOrigin = CGPoint(x: 600, y: 200)
            let r = model.openRect, middle = CGPoint(x: r.midX, y: r.midY), beside = CGPoint(x: r.minX - 60, y: r.midY)
            say("under the open window: refused, no question", never(judged(middle)), judged(middle))
            say("on its border too", never(judged(CGPoint(x: r.minX - 1, y: r.midY))), "")
            say("beside it as before", judged(beside) == RiskRules.judge(c, s), judged(beside))
            say("one covered place of several is enough", never(RiskRules.together([judged(beside), judged(middle)])), "")
            let far = CGPoint(x: r.maxX + 60, y: r.midY), above = CGPoint(x: r.minX - 60, y: r.minY - 60)
            say("a line that only crosses it in the middle", !hands.covers(beside) && !hands.covers(far) && hands.crossesBubble([beside, far]), "")
            say("its second part crosses", hands.crossesBubble([above, beside, far]), "")
            say("a line beside it is free", !hands.crossesBubble([above, beside]) && !hands.crossesBubble([above, CGPoint(x: r.maxX + 60, y: r.minY - 60)]), "")
            say("a single point counts", hands.crossesBubble([middle]) && !hands.crossesBubble([beside]), "")
            model.isOpen = false; model.anchor = CGPoint(x: 200, y: 200)
            let pill = CGPoint(x: model.pillRect.midX, y: model.pillRect.midY)
            say("folded: the bubble and its pill count, the old place of the window doesn't", never(judged(model.anchor)) && never(judged(pill)) && !never(judged(middle)), "")
            say("without Bubble's own window nothing changes", { let bare = MacHands(); return !bare.covers(middle) && !bare.crossesBubble([beside, far]) }(), "")
        }
        say("two different questions stay two", RiskRules.together([.ask("A?"), .safe, .ask("B?"), .ask("A?")]) == .ask("A? B?"), ""); say("never wins", RiskRules.together([.ask("A?"), .never("no")]) == .never("no"), "")
        // Cut off by Stop: still not read.
        do { let n = eyes([""], code: [false]), e = button(); _ = await n.look(at: e, safari, nil, halted: { true }); say("stopped in the middle asks", judge(n, e) == question, judge(n, e)) }
        do { let n = eyes([""]), e = button(); n.skipped(e, safari); say("no time left asks", judge(n, e) == question, judge(n, e)) }
        // Limits that don't ask: no permission, too small, too large.
        do { let n = eyes([nil], allowed: false), e = button(); _ = await n.look(at: e, safari, nil, halted: { false }); n.skipped(e, safari); say("without Screen Recording no question at every click", !RiskRules.pays(judge(n, e)), judge(n, e)) }
        for size in [CGSize(width: 900, height: 600), CGSize(width: 5, height: 5)] { let n = eyes([nil], code: [false]), e = button(size: size); _ = await n.look(at: e, safari, nil, halted: { false }); say("size \(size) doesn't ask", !RiskRules.pays(judge(n, e)), judge(n, e)) }
        // A later look that succeeds takes the question away, a failing one keeps it.
        do {
            let seen = Seen(), n = eyes([nil, nil, nil, ""], seen), e = button()
            _ = await n.look(at: e, safari, nil, halted: { false }); try? await Task.sleep(for: .seconds(2.1))
            say("it is kept while nobody answers", judge(n, e) == question, judge(n, e))
            _ = await n.look(at: e, safari, nil, halted: { false }); say("still not read: the same question", judge(n, e) == question && seen.pictures == [0.3, 1, 0.3], seen.pictures); try? await Task.sleep(for: .seconds(2.1))
            _ = await n.look(at: e, safari, nil, halted: { false }); say("read at last: no question", !RiskRules.pays(judge(n, e)), judge(n, e))
        }
        for (all, kept) in [([("Buy now", 0.1)], "Buy now"), ([("~l", 0.1)], ""), ([("Hills", 0.9), ("iz", 0.2)], "Hills"), ([("Special", 0.9), ("Buy", 0.2)], "Special\nBuy"), ([("Next", 0.5)], "Next"), ([], "")] as [([(String, Float)], String)] {
            let w = Nameless.weighed(all.map { .init(text: $0.0, box: .zero, sure: $0.1) }); say("faint words \(all) become “\(kept)”", w == kept, w)
        }
        // The reader itself says which it was. A newly built program loads Apple's models first: 24 s, once.
        func paper(_ text: String) -> CGImage {
            let c = CGContext(data: nil, width: 400, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 400, height: 100)); c.textPosition = CGPoint(x: 40, y: 35)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])), c); return c.makeImage()!
        }
        let empty = await ScreenWords.seen(paper(""), limit: 150, first: true); say("an empty picture was read", empty == [], empty as Any)
        let buy = await ScreenWords.seen(paper("Buy now"), limit: 150, first: true); say("words are words", buy?.map(\.text).joined(separator: " ") == "Buy now", buy as Any)
        let halt = Task { await ScreenWords.seen(paper("Buy now"), limit: 150, first: true) }; halt.cancel(); let cut = await halt.value; say("a stopped reading isn't empty", cut == nil || cut?.isEmpty == false, cut as Any)
    }
}
