# Security

Reach forwards keystrokes, passwords included, and lets another Mac type on yours.
This page says what it protects against and what it doesn't.

## Reporting a vulnerability

Please don't open a public issue. Use
[Report a vulnerability](https://github.com/petterblaasmo/reach/security/advisories/new)
on GitHub, which reaches the maintainer privately.

## What Reach protects against

- **Someone on the same network reading your input.** Every frame is encrypted and
  authenticated with ChaCha20-Poly1305.
- **Someone on the same network typing on the shared Mac.** A peer has to seal a
  valid frame with keys derived from the shared key. One that can't is dropped.
- **Being watched without knowing.** The shared Mac shows its screen only after someone
  ticks **Let Others See This Screen** there. Its menu bar names everyone who is
  watching, and unticking it cuts them off at once.
- **Replayed traffic.** Session keys are derived from a fresh random challenge for
  every connection, and frames within a connection carry a sequence number that must
  increase.
- **Guessing the key from recorded traffic.** The shared key is stretched with
  PBKDF2-HMAC-SHA256, 200 000 rounds. Use a long key all the same.

[How it works](docs/how-it-works.md#the-connection) has the details.

## What it doesn't protect against

- **Anyone who has the shared key.** The key is the only credential. Whoever has it
  and can reach the shared Mac on the network can type on it, and see its screen if
  that's turned on. There are no per-person keys to revoke. If the key gets out, change it on every Mac.
- **A key that leaks later.** There is no forward secrecy. Someone who recorded your
  traffic and learns the key afterwards can decrypt those recordings, keystrokes and
  the screen included.
- **Someone with access to your user account.** The shared key is stored unencrypted
  in Reach's preferences (`~/Library/Preferences/local.reach.plist`), not in the
  Keychain. Any app running as you can read it.
- **The shared Mac itself.** Whoever is in control can do anything its logged-in user
  can, which includes turning on **Let Others See This Screen**.
- **Knowing that Reach is there.** The shared Mac advertises its computer name over
  Bonjour, and the port is open to the local network.

## Good to know

- Reach is meant for a network you trust, such as an office or home network. Don't
  forward its port to the internet. To reach it from elsewhere, use a VPN.
- While in control, Reach switches off system shortcuts on your own Mac with a
  private macOS call, and restores them afterwards. See
  [How it works](docs/how-it-works.md#system-shortcuts).
- Besides the shared Mac, Reach talks to one thing: GitHub, to look for a new release.
  It sends nothing about you or your Mac beyond what any web request carries. Untick
  **Update Automatically** in the menu and it makes no such requests. There are no
  analytics.

## Updates

Reach installs new versions by itself, which makes the update path part of what you
trust.

- A download is installed only if it satisfies the code-signing requirement of the
  copy that's running: the same bundle identifier, signed with the same Apple
  Developer ID. The check is done by macOS's own code-signing API.
- Neither GitHub's answer nor the download is trusted on its own. A release that was
  tampered with, or swapped for another app, fails that check and is deleted.
- The version is read from inside the signed app, so an older release can't be
  passed off as an update.
- What's left is the developer's signing certificate. Whoever holds it can ship an
  update to everyone with automatic updates on.
- A copy you built yourself isn't signed with a Developer ID and never updates itself.
