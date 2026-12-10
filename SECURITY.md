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
- **Replayed traffic.** Session keys are derived from a fresh random challenge for
  every connection, and frames within a connection carry a sequence number that must
  increase.
- **Guessing the key from recorded traffic.** The shared key is stretched with
  PBKDF2-HMAC-SHA256, 200 000 rounds. Use a long key all the same.

[How it works](docs/how-it-works.md#the-connection) has the details.

## What it doesn't protect against

- **Anyone who has the shared key.** The key is the only credential. Whoever has it
  and can reach the shared Mac on the network can type on it, and there are no
  per-person keys to revoke. If the key gets out, change it on every Mac.
- **A key that leaks later.** There is no forward secrecy. Someone who recorded your
  traffic and learns the key afterwards can decrypt those recordings, keystrokes
  included.
- **Someone with access to your user account.** The shared key is stored unencrypted
  in Reach's preferences (`~/Library/Preferences/local.reach.plist`), not in the
  Keychain. Any app running as you can read it.
- **The shared Mac itself.** Whoever is in control can do anything its logged-in user
  can.
- **Knowing that Reach is there.** The shared Mac advertises its computer name over
  Bonjour, and the port is open to the local network.

## Good to know

- Reach is meant for a network you trust, such as an office or home network. Don't
  forward its port to the internet.
- While in control, Reach switches off system shortcuts on your own Mac with a
  private macOS call, and restores them afterwards. See
  [How it works](docs/how-it-works.md#system-shortcuts).
- Reach makes no connections other than to the shared Mac. It has no analytics and no
  update check.
