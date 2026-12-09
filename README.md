# Reach

Control a shared Mac's mouse and keyboard from your own Mac. Double-tap **right ⌘**
to take control, double-tap again to come back. You look at the shared Mac's own
screen, so no video is sent: only input, a few bytes per event.

## Set up

1. `./scripts/bundle.sh` → `build/Reach.zip`. Copy it to all three Macs and move
   `Reach.app` to `/Applications`.
2. The first time you open it: right-click → Open (it isn't notarized). If macOS still
   refuses: `xattr -dr com.apple.quarantine /Applications/Reach.app`.
3. In the menu bar icon:
   - **Shared Mac:** "This is the shared Mac". Allow Reach under **Accessibility**.
   - **Your own Mac:** "This Mac controls the shared Mac". Allow Reach under
     **Accessibility** and **Input Monitoring**, and allow local network access.
   - On all three: **Set shared key…** with the same key (12+ characters).
4. Your Mac finds the shared Mac on its own. If not, use **Connect to address…**.

After granting permissions, quit and reopen Reach if it doesn't pick them up.

## Use

| | |
|---|---|
| Double-tap right ⌘ | Take control (Tink). Your cursor freezes, everything goes to the shared Mac |
| Double-tap right ⌘ again | Back to your own Mac (Pop) |
| Funk sound | Not connected yet |
| Someone else double-taps | They take over; your Mac gets its input back |

The shared Mac's menu bar shows who's in control.

## Latency

Every event is sent the moment it happens (TCP with no-delay, Wi-Fi voice queue).
Loopback, including encryption: about 0.2 ms median (`swift test`). Over the network
it's mostly down to the connection:

| Link | Typical |
|---|---|
| Thunderbolt cable (Thunderbolt Bridge) | < 1 ms |
| Ethernet | ~1 ms |
| Same Wi-Fi | 2–5 ms, with occasional spikes |

## Security

Traffic is encrypted (ChaCha20-Poly1305) with keys from the shared key, salted per
connection, with replay protection. Without the key, a Mac on the network can neither
read your keystrokes nor type on the shared Mac. The key is stored in Reach's
preferences on each Mac.

## Limits

- Trackpad gestures (pinch, rotate, smart zoom, swipes) are replayed as raw events, so
  both Macs need the same major macOS version.
- Media keys (volume, brightness) still act on your own Mac.
- While a password field is focused on *your* Mac, macOS hides keystrokes from Reach.
  Click somewhere else first.
- Rebuilding with ad-hoc signing resets the permissions. Build with
  `SIGN_IDENTITY="Developer ID Application: …" ./scripts/bundle.sh` to keep them.
