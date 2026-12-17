# How Reach works

Reach is one menu bar app with two roles. On your own Mac it is a **sender**: it
watches your input and, while you're in control, forwards it instead of letting your
Mac act on it. On the shared Mac it is a **receiver**: it replays what it's sent as if
it came from that Mac's own keyboard and trackpad.

```
 your Mac (sender)                                   shared Mac (receiver)
┌──────────────────────────┐                        ┌──────────────────────────┐
│ event tap                │   TCP 52741, sealed    │ open and check order     │
│  → Message               │  ───────────────────▶  │  → Message               │
│  → seal (ChaCha20)       │   one frame per event  │  → post as a CGEvent     │
└──────────────────────────┘                        └──────────────────────────┘
```

## Where the code is

| File | What it does |
|---|---|
| `Sources/ReachCore/Message.swift` | Everything that crosses the wire, and its binary encoding |
| `Sources/ReachCore/Crypto.swift` | Key stretching and the per-connection cipher |
| `Sources/ReachCore/Link.swift` | A TCP connection carrying length-prefixed frames |
| `Sources/ReachCore/Video.swift` | Compresses pictures and puts them back together |
| `Sources/ReachCore/FramePacer.swift` | Decides when the line has room for a picture |
| `Sources/ReachCore/KeyboardWatch.swift` | Notices when macOS keeps key presses from the tap |
| `Sources/ReachCore/Updater.swift` | Finds, checks and swaps in a newer release |
| `Sources/Reach/Sender.swift` | Event tap, double-tap detection, connection to the shared Mac |
| `Sources/Reach/Receiver.swift` | Listener, sessions, who is in control |
| `Sources/Reach/EventPoster.swift` | Turns messages back into input on the shared Mac |
| `Sources/Reach/ScreenFeed.swift` | Captures the shared Mac's screen for one viewer |
| `Sources/Reach/Viewer.swift` | The window that shows it |
| `Sources/Reach/SystemShortcuts.swift` | Switches the local Mac's system shortcuts off while in control |
| `Sources/Reach/App.swift` | Menu bar item, settings, permission prompts |

`ReachCore` has no UI and is what the tests cover.

## Capturing input

The sender installs a `CGEventTap` at the HID level, the earliest point an app can
see input. Every event passes through its callback:

- **Not in control:** the event is returned untouched. The only thing looked at is
  whether it completes a double-tap of right ⌘: two clean taps within 350 ms, with no
  other key, click or scroll in between, so ordinary ⌘ shortcuts never trigger it.
- **In control:** the event is turned into a `Message`, sent, and swallowed, so your
  own Mac doesn't react to it. Two exceptions when the shared Mac supports pasting
  (below): fn, and space while fn is down, stay on your Mac.

Input is sent as raw facts: key codes, pointer deltas, modifier flags. The shared Mac
turns key codes into characters with its own keyboard layout.

### Dictation and app pastes

A dictation app such as Snakk records on fn+space, then pastes by putting the text on
the clipboard and posting ⌘V. While you're in control:

- fn and fn+space stay on your Mac, so the app records with your Mac's microphone. fn
  alone isn't forwarded, since on the shared Mac it would open the emoji picker; other
  keys still carry the fn flag across, so fn+arrow works there.
- A ⌘V that an app posted (it carries a process id, typed keys don't) is sent with
  your clipboard's text in front of it, on the same ordered connection, so the text is
  on the shared Mac's clipboard before the ⌘V lands. A ⌘V you type pastes the shared
  Mac's own clipboard, as before.

Both only happen once the shared Mac has said it supports them (`pasteReady`), so a
newer Mac controlling an older one behaves as before.

The pointer on your own Mac is detached from the mouse while you're in control and
put back if it drifts, so it's where you left it when you return.

### When macOS keeps the keyboard back

There are two situations where a tap gets the pointer but no key presses: Reach isn't
allowed under Input Monitoring, or an app has turned on secure input for a password
field. Taking control then would move your mouse to the shared Mac and leave your
typing on your own.

macOS counts every hardware key press, whoever gets to see it. `KeyboardWatch`
compares that count with what the tap was handed. If keys were pressed since Reach
started and none reached the tap, Reach refuses to take control and says what's in the
way. It keeps checking four times a second while in control, and hands control back
if a password prompt takes the keyboard.

### System shortcuts

The window server handles shortcuts like ⌘-Tab before any event tap sees them. To
forward them, Reach switches them off on your own Mac while you're in control
(`CGSSetSymbolicHotKeyEnabled`, a private call) and switches them back on afterwards.
Only shortcuts that were on are touched. The list is saved first, so if Reach crashes
while in control it restores them the next time it starts.

## Replaying input

The receiver posts each message as a `CGEvent` from the HID system state. It keeps
track of the pointer position, the buttons and keys held down and the modifiers, so
that:

- moves become drags while a button is held,
- the pointer stops at the outer edges of the screens,
- everything still held is released when control ends or a connection drops, so ⌘ or
  a mouse button never sticks.

Trackpad gestures (pinch, rotate, swipe, smart zoom) can't be built from parts with
public API. The sender serializes the gesture's own `CGEvent`, and the receiver
replays it at its pointer position with its own clock's timestamp. That format
belongs to macOS, which is why gestures need the same major version on both Macs.

## Who is in control

Any number of senders can be connected. `activate` from one makes it the controller;
if another was in control, it gets `revoked` with the new controller's name and gives
its Mac its input back. Messages from anyone but the controller are ignored.

## Showing the screen

The viewer opens a connection of its own, to the same port and with the same handshake,
and starts it with `watch` instead of `hello`. That keeps pictures out of the way of key
presses, and one connection per picture stream leaves room for others than the whole
screen later. A connection that watches can't control anything.

```
 shared Mac                                                         your Mac
 capture ─▶ newest picture ─▶ HEVC ─▶ videoPart, videoPart… ─────▶ decode and show
                   ▲                                                    │
                   └── room for another? ◀──── pictureArrived ◀─────────┘
```

- **Capture** is ScreenCaptureKit, scaled down to at most the number of pixels in
  1440p. It only delivers a picture when something changed.
- **Compression** is the media engine's HEVC, or H.264 on a Mac without it, with nothing
  that holds a picture back. Only the first picture stands alone; TCP loses nothing, so
  the rest can build on the one before.
- **Pacing.** A picture waiting in a network queue is old when it arrives. So the viewer
  confirms each one, which tells `FramePacer` how long the line takes when it's empty
  and how much it delivers. When there's no room, new pictures replace the one that's
  waiting instead of joining a queue. On a simulated 6 Mbit/s line that's the difference
  between 0.15 and 22 seconds of delay.
- **Touch-ups.** Pictures of things that move are a little soft, and a screen that then
  stands still sends no new one. The last picture is therefore sent again four times, and
  each adds detail. After that nothing is sent until something changes.
- **A covered window.** Pictures aren't confirmed while the window is minimized or
  covered, so the shared Mac stops sending until it's back.

Every viewer gets a capture and an encoder of their own, since their lines differ. All of
it goes away with the window.

## Updates

Fifteen seconds after it opens, and every six hours after that, Reach asks GitHub's
API for the repository's latest release. If its version is higher than the running
one, `Updater`:

1. downloads `Reach.zip` into a temporary folder on the same volume as the app,
2. unpacks it with `tar`, which refuses entries that would land outside that folder,
3. checks the unpacked app against the running copy's *designated requirement*: the
   same bundle identifier and the same Developer ID. This is the only thing that
   makes a download trusted,
4. reads the version from inside that signed app and makes sure it really is newer,
5. swaps it into place with a single rename and reopens Reach.

The swap waits until nobody is in control through this Mac or watching a screen, and no
dialog is open, because reopening drops the connection for a second. Anything that fails a check is
deleted, and the next round starts from scratch.

A copy that isn't signed with a Developer ID, such as one built from source, has no
developer to hold a download to. It doesn't check at all, and the two menu items are
hidden.

## The connection

The receiver listens on TCP port 52741 and advertises `_reach._tcp` over Bonjour. The
sender browses for that service, or connects to an address typed by hand.

Latency is what matters, so:

- `TCP_NODELAY` is on. Nagle's algorithm would hold small packets for about 40 ms.
- Packets are marked for the interactive voice class, which Wi-Fi sends first.
- Keepalives notice a dead link within about 6 seconds, and the sender reconnects by
  itself.

### Frames

Each frame is a 2-byte little-endian length followed by that many bytes, 16 384 at
most.

### Handshake

1. The receiver sends a random 32-byte challenge, unencrypted.
2. Both sides derive two session keys from the shared key and the challenge, one for
   each direction.
3. The sender sends `hello` (or `watch`, to see the screen) with the person's name,
   sealed. If the receiver can't
   open it, the keys differ and it hangs up. A peer that hasn't said `hello` within
   5 seconds is dropped.

There is no separate authentication step: being able to seal a valid frame is the
proof.

### Encryption

| Step | How |
|---|---|
| Shared key → master key | PBKDF2-HMAC-SHA256, 200 000 rounds, once at launch |
| Master key + challenge → session keys | HKDF-SHA256, one key per direction |
| Each frame | ChaCha20-Poly1305 with a random nonce |
| Replay protection | A 64-bit sequence number inside each frame; it must increase |

Because the challenge is new for every connection, frames recorded from an earlier
session don't open in a later one.

### Messages

After decryption a frame is an 8-byte sequence number, a 1-byte tag and the fields
below, all little-endian.

| Tag | Message | Fields |
|---|---|---|
| 1 | `hello` | name, then 1 if the sender can send `clipboard`, then 1 if it can show the screen (older receivers ignore both) |
| 2 | `activate` | |
| 3 | `deactivate` | |
| 4 | `move` | dx, dy (Float32) |
| 5 | `button` | index, down, click count, modifier flags |
| 6 | `scroll` | dy, dx, continuous, phase, momentum phase |
| 7 | `key` | key code, down, autorepeat, modifier flags |
| 8 | `modifiers` | key code, modifier flags |
| 9 | `revoked` | name of the new controller |
| 10 | `gesture` | serialized `CGEvent` |
| 11 | `pasteReady` | none. Receiver → sender, only to senders whose `hello` said they paste |
| 12 | `clipboard` | UTF-8 text, up to 16 000 bytes |
| 13 | `screen` | 1 if the screen can be seen. Receiver → sender, only to senders whose `hello` said they can show it, and to a viewer that's turned away |
| 14 | `watch` | name |
| 15 | `videoFormat` | codec (1 HEVC, 2 H.264), count, then each parameter set with its length (UInt16) |
| 16 | `videoPart` | 1 if it's the picture's last part, then up to 16 000 bytes |
| 17 | `pictureArrived` | |

Unknown tags and truncated messages are rejected.
