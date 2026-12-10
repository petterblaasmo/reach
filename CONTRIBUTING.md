# Contributing

Thanks for wanting to help. Bug reports, fixes and ideas are all welcome.

## Reporting a bug

[Open an issue](https://github.com/petterblaasmo/reach/issues) with:

- the macOS version on both Macs,
- the first line of Reach's menu on each,
- what you did and what happened.

For anything that could let someone read or send input without the shared key, see
[SECURITY.md](SECURITY.md) instead.

## Building

You need Xcode 16 or its command line tools. There are no dependencies.

```sh
swift build
swift test
./scripts/bundle.sh   # build/Reach.app
```

`swift test` covers the wire format, the encryption and a loopback handshake. Input
capture and replay need real permissions and two Macs, so try those by hand: one Mac
as the shared Mac, one controlling it.

macOS ties the Accessibility and Input Monitoring grants to the app's signature. An
ad hoc build gets a new one every time, and you'd have to allow it again after each
rebuild. Sign with a certificate of your own to avoid that:

```sh
SIGN_IDENTITY="Apple Development: you@example.com (TEAMID)" ./scripts/bundle.sh
```

[How it works](docs/how-it-works.md) explains the design and where things live.
[Releasing](docs/releasing.md) is for maintainers.

## Pull requests

- Keep each one to a single change. Two small pull requests are easier to review than
  one large one.
- Use [Conventional Commits](https://www.conventionalcommits.org) for commit
  messages: `fix: release held keys when the link drops`.
- Match the style of the file you're in. Comments say why, not what.
- If you change what crosses the wire, add the case to
  `Tests/ReachCoreTests/ReachCoreTests.swift`.
- Say how you tested it, and on which macOS versions.

Reach is deliberately small: one app, no dependencies, no settings beyond what's
needed to connect. Changes that keep it that way are the easiest to accept. If you
have something larger in mind, open an issue first so we can talk it through.
