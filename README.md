<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/hero-dark.svg">
  <img src="docs/hero-light.svg" width="760" alt="Two Macs send their keyboard and trackpad to one shared Mac. The one that double-tapped right Command is in control.">
</picture>

<img src="docs/icon.png" width="96" alt="">

# Reach

**Your keyboard and trackpad, on the Mac across the room.**

Double-tap right ⌘ and everything you type, click, scroll and pinch goes to a shared
Mac on your network. Double-tap again and you're back on your own.

[![Release](https://img.shields.io/github/v/release/petterblaasmo/reach?label=release)](https://github.com/petterblaasmo/reach/releases/latest)
![macOS 13+](https://img.shields.io/badge/macOS-13%2B-blue)
![Apple Silicon and Intel](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-blue)
[![MIT license](https://img.shields.io/badge/license-MIT-green)](LICENSE)

[Download](https://github.com/petterblaasmo/reach/releases/latest) ·
[How it works](docs/how-it-works.md) ·
[Troubleshooting](docs/troubleshooting.md)

</div>

## What it's for

A Mac that several people use but nobody sits at: the one driving the big screen in
the meeting room, a build machine, a studio Mac. You look at its own screen, so Reach
only has to send your input, a few bytes per event, which is why it feels like the
keyboard is plugged straight in. And when you're not in the room, it can show you the
screen too.

- **One gesture.** Double-tap right ⌘ to take control, double-tap to come back.
- **Everyone can connect at once.** Whoever double-tapped last is in control; the
  shared Mac's menu bar shows who that is.
- **The whole trackpad.** Pinch, rotate, smart zoom and swipes come along, as do
  ⌘-Tab, Mission Control, Spotlight and screenshots.
- **The screen, when you're elsewhere.** Open a window with the shared Mac's screen, if
  that Mac allows it. Nothing is captured or sent unless someone has it open.
- **Encrypted.** Nobody else on the network can read your keystrokes or type on the
  shared Mac.
- **Small.** One menu bar app, no dependencies, no account, no server.
- **Keeps itself current.** New versions install by themselves when nobody is in
  control. You can switch that off in the menu.

## Install

1. Download `Reach.zip` from the [latest release](https://github.com/petterblaasmo/reach/releases/latest).
2. Unzip it and move **Reach** to Applications. Do this on the shared Mac and on
   every Mac that will control it.

Reach is signed and notarized, so it opens like any other app. It needs macOS 13 or
later and runs on both Apple Silicon and Intel.

After that it updates itself: a few times a day it asks GitHub for the newest release
and installs it when nobody is in control. An update is only installed if it's signed
by the same developer as the copy you have. **Update Automatically** in the menu
turns this off, and **Check for Updates…** does it on request.

## Set up

Open Reach on each Mac. It lives in the menu bar.

| | On the shared Mac | On your own Mac |
|---|---|---|
| **1. Choose the role** | This is the shared Mac | This Mac controls the shared Mac |
| **2. Allow in Privacy & Security** | Accessibility | Accessibility, Input Monitoring and Local Network |
| **3. Set shared key…** | The same key on every Mac, 12 characters or more | The same key |

Your Mac finds the shared Mac by itself. If it doesn't, choose **Connect to
address…** and type the shared Mac's IP address or `name.local`.

macOS applies new permissions when an app starts, so quit and reopen Reach after
allowing them.

## Use

| | |
|---|---|
| Double-tap right ⌘ | Take control. You hear *Tink*, your pointer stays put and everything goes to the shared Mac |
| Double-tap right ⌘ again | Back to your own Mac (*Pop*) |
| Someone else double-taps | They take over and your Mac gets its input back |
| *Funk* | Control couldn't be taken. The menu bar icon says why |
| **Show Shared Mac's Screen** in the menu | Opens a window with its screen. See [below](#see-the-screen) |
| fn + space | Stays on your Mac, so a dictation app like Snakk records with your own mic. When it pastes, the text lands on the shared Mac |

## See the screen

1. On the shared Mac, tick **Let Others See This Screen** in Reach's menu and allow
   Reach under Screen Recording. It's off until someone does this.
2. On your Mac, choose **Show Shared Mac's Screen**. Double-tap right ⌘ to take control,
   as always.

The shared Mac's menu bar says who is watching. Close the window and nothing more is
sent.

Away from that network, connect both Macs with a VPN such as Tailscale and use
**Connect to address…** with the shared Mac's name or address there.

## Latency

Every event is sent the moment it happens. On one Mac, encryption included, a round
trip takes about 0.2 ms (`swift test` measures it). Between Macs it comes down to the
network:

| Link | Typical |
|---|---|
| Thunderbolt cable (Thunderbolt Bridge) | under 1 ms |
| Ethernet | about 1 ms |
| Same Wi-Fi | 2–5 ms, with occasional spikes |

The screen comes at up to 1440p and 60 pictures a second. Compressing and unpacking a
picture adds 10–20 ms to the network's share. On a line that can't keep up you get fewer
pictures, not older ones.

## Security

Traffic is encrypted with ChaCha20-Poly1305. The keys come from the shared key and
are different for every connection, and replayed traffic is rejected. A Mac without
the key can connect to the port, but it can't read your input or send any, and is
dropped.

The shared key is the whole lock: anyone who has it can type on the shared Mac, and
see its screen if that's turned on.
[SECURITY.md](SECURITY.md) says what Reach does and doesn't protect against, and how
to report a problem.

## Limits

- Trackpad gestures are replayed as recorded, so both Macs need the same major macOS
  version for them. Everything else works across versions.
- The screen view shows the main display, without sound. It can't show the login window
  or a locked screen. Up to 20 Mbit/s while things move, nothing while they don't.
- macOS asks again now and then, about once a month, whether Reach may record the shared
  Mac's screen.
- Media keys (volume, brightness) still act on your own Mac.
- fn and fn + space stay on your own Mac while you're in control. When a dictation app
  pastes, the text is sent along and stays on the shared Mac's clipboard. Pastes up to
  16 000 characters, text only. Both Macs need a version with this.
- While a password field has the keyboard on *your* Mac, macOS keeps key presses to
  itself. Reach won't take control then and tells you which app is holding it.
- Reach turns off your own Mac's system shortcuts while you're in control, so they
  reach the shared Mac instead, and turns them back on when you return. This uses a
  private macOS call.

## Something not working?

The menu bar icon's first line says what Reach is waiting for. The usual suspects:

| What you see | Fix |
|---|---|
| A warning icon and "Reach can't see your keyboard" | Allow Reach under Input Monitoring, then quit and reopen it |
| "No shared Mac found on this network" | Allow Local Network access, or use **Connect to address…** |
| "…rejected the shared key" | Set the same key on both Macs |
| **Show Shared Mac's Screen** is greyed out | Tick **Let Others See This Screen** on the shared Mac, and update Reach on both |
| Nothing moves on the shared Mac | Allow Reach under Accessibility there, then quit and reopen it |

More in [Troubleshooting](docs/troubleshooting.md).

## Build from source

You need Xcode 16 or its command line tools.

```sh
git clone https://github.com/petterblaasmo/reach.git
cd reach
swift test            # protocol, encryption and loopback latency
./scripts/bundle.sh   # build/Reach.app and build/Reach.zip
```

A build without a certificate is signed ad hoc, and macOS then asks for the
permissions again after every rebuild. Sign with your own certificate to keep them:

```sh
SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)" ./scripts/bundle.sh
```

## Contributing

Bug reports and pull requests are welcome. [CONTRIBUTING.md](CONTRIBUTING.md) covers
how the code is laid out and how to try a change, and
[How it works](docs/how-it-works.md) explains the design.

## License

[MIT](LICENSE)
