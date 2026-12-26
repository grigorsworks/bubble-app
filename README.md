<p align="center"><img src="assets/logo.png" width="140" alt="Bubble"></p>

<h1 align="center">Bubble</h1>

<p align="center"><b>The free, open-source alternative to OpenAI Skydive that asks before it pays.</b><br>
You talk. It sees your screen, clicks and types for you.</p>

<p align="center"><a href="https://github.com/grigorsworks/bubble-app/releases/latest/download/Bubble-macOS.dmg"><b>Download for Mac</b></a> &nbsp;·&nbsp; <a href="https://wayzerr.com/bubble">Website</a></p>

<p align="center"><img src="assets/bubble.gif" width="560" alt="An animation of Bubble answering a message"><br><sub>An animation, not a screen recording.</sub></p>

## What it does

- **Just talk.** Ask about what's on your screen, or ask Bubble to do it.
- **You see every move.** Bubble has its own blue pointer, and Stop ends it at once.
- **It asks first.** Before it pays, sends or deletes. "Allow everything" doesn't switch off the questions about paying. It can still miss one, see [below](#this-is-an-early-version).
- **Private apps stay private.** Block an app or website and Bubble won't look at it or click in it.
- **It keeps a list** of what it did, on your Mac, with Undo where that's possible.
- **It talks back**, with a voice that runs on your Mac. You can switch it off.

## What you need

- A Mac with Apple silicon and macOS 26 or newer
- Your own AI. If you have a Claude plan, Bubble runs the normal Claude Code app on your Mac, signed in by you: no API key needed. Or use a key from Claude, OpenAI, Google Gemini, xAI, OpenRouter, Groq, Mistral or DeepSeek

Bubble is free and adds no limit of its own. Your AI's price and limits still count, and Anthropic may change how it counts use by other apps.

## Download

**The quick way:** click [Download for Mac](https://github.com/grigorsworks/bubble-app/releases/latest/download/Bubble-macOS.dmg). It always gives you the newest version. The same button is on [wayzerr.com/bubble](https://wayzerr.com/bubble).

**From this GitHub page:**

1. Click **Releases** on the right side of this page (on a phone, further down), or open [the newest release](https://github.com/grigorsworks/bubble-app/releases/latest).
2. Under **Assets**, click `Bubble-macOS.dmg`.

You can leave the other files alone. `SHA256SUMS` is only for checking that your download is the real one: `shasum -a 256 Bubble-macOS.dmg` should show the same long number. "Source code" is the code, not the app.

A version for Windows and Linux is being worked on.

## Install

1. Open `Bubble-macOS.dmg` and drag Bubble to Applications.
2. Open Bubble once. macOS says it can't check it, because Bubble isn't registered with Apple yet.
3. Go to System Settings > Privacy & Security and click **Open Anyway**. You only do this once.
4. Connect your AI in Bubble's settings.

macOS then asks for the microphone, screen recording and accessibility. Bubble needs them to hear you, see the screen and click.

## What leaves your Mac

What you ask, and what Bubble reads or sees on the screen to do it, goes to the AI you connected. The list of what it did stays on your Mac.

## This is an early version

- It can still miss a payment, for example when a button has a wrong name, such as "Photo of a lamp", or has no name on a page Bubble doesn't take for a shop. Keep an eye on it in shops.
- On pages it can't read, such as web games and drawing pages, it asks at nearly every click.
- At the very first task Safari may show Bubble a page without its buttons, so Bubble says it can't find one. Ask again.
- So far only Claude through Claude Code has been tried for real. The other AIs are built in but hardly tested.
- The Windows and Linux app in `desktop/` has never run on a real Windows or Linux computer.
- There are no automatic updates yet. New versions appear under Releases.

Something broke? [Open an issue](https://github.com/grigorsworks/bubble-app/issues). It really helps.

## Build it yourself

You need Xcode with Swift 6.2.

1. The voice model is too big for this repository. Download [this archive](https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-multi-lang-v1_0.tar.bz2) and copy only `model.int8.onnx` into `Kokoro/model/`.
2. Check it with `shasum -a 256 Kokoro/model/model.int8.onnx`. It should be `75635ea3b85a32d00094dcdd61a258aba87c160f7c264c304a7b3ae9d734195e`.
3. Run `mkdir -p out && BUBBLE_OUT="$PWD/out" ./build.sh`. The app is in `out/`.

## License

[MIT](LICENSE). The voice is [Kokoro](Kokoro/model/LICENSE-Kokoro) (Apache 2.0) on [ONNX Runtime](Kokoro/model/LICENSE-ONNXRuntime) (MIT).

Made by [Wayzerr](https://wayzerr.com). Not connected to OpenAI or Anthropic.
