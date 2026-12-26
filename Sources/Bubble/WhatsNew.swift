/// What changed in this version, one short plain line each. Shown on Settings → Updates.
/// Rewrite it for every release.
enum WhatsNew {
    static let notes: [String] = [
        "In shops Bubble now also asks before it presses something whose purpose it can't tell, such as a button that is only a picture. Before, it could press that without asking.",
        "On other pages it looks at such a button first, and asks when it points to paying or can't be read in time. That can take a moment longer.",
        "If it can't read a page at all, it asks before it clicks there or presses Return. So in web games and drawing pages it asks at nearly every click, also with “Allow everything” on, and each line of a drawing needs its own yes.",
        "It also asks before it slides a “slide to pay” bar.",
        "One yes counts for one press that may cost money. In shops whose buttons have no names you will see more questions than before.",
        "It can still miss a payment, for example when a button has a wrong name, or when Bubble doesn't see that the page sells something. Without the permission to see your screen it can't read buttons that are only pictures. Keep an eye on it in shops.",
        "A question that waits for you now shows in every chat and in Settings.",
        "When it's about money, a typed or spoken yes counts only if you could see the question or heard it read aloud. A click always counts, and so does a no.",
        "Scrolling, and a click by place after your yes, now also work while the mouse pointer rests on Bubble's own window.",
        "Bubble no longer takes the keyboard away while you are writing to it. It waits until you pause.",
        "If you're writing to Bubble when it starts an app, the app waits in the background until you pause, or stays there if you go on writing.",
    ]
}
