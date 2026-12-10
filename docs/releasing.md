# Releasing

A release is `Reach.zip` on GitHub: a universal app, signed with a Developer ID
certificate and notarized by Apple, so it opens without a warning.

## Once

1. A **Developer ID Application** certificate in your keychain, from the Apple
   Developer Program. `security find-identity -v -p codesigning` lists what you have.
2. Notarization credentials, saved under a name of your choice:

   ```sh
   xcrun notarytool store-credentials my-profile
   ```

   It asks for your Apple ID, team ID and an
   [app-specific password](https://support.apple.com/102654).
3. The [GitHub CLI](https://cli.github.com), signed in with `gh auth login`.

## Each release

From the commit you want to release, normally the tip of `main`, pushed and with
nothing uncommitted:

```sh
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE=my-profile \
./scripts/release.sh 1.2.3
```

The script:

1. runs the tests,
2. builds the universal app with that version and signs it,
3. sends it to Apple and waits for the verdict, usually a minute or two,
4. staples the notarization ticket to the app and checks that Gatekeeper accepts it,
5. creates the tag `v1.2.3` and a GitHub release with `Reach.zip`, with notes
   generated from the merged pull requests.

Add `DRAFT=1` to look the release over before it's public, then publish it on GitHub.

## From GitHub Actions

The same script runs in the **Release** workflow, so a release doesn't need your Mac:

```sh
gh workflow run release.yml -f version=1.2.3 -f draft=false
```

or Actions → Release → Run workflow. It releases the tip of `main`. Left alone,
`draft` is on and you get a draft release to look over.

The workflow reads five secrets from the `release` environment, which only `main` is
allowed to use:

| Secret | What |
|---|---|
| `DEVELOPER_ID_P12` | The Developer ID Application certificate with its private key, as base64 of a `.p12` |
| `DEVELOPER_ID_P12_PASSWORD` | The password of that `.p12` |
| `NOTARY_KEY` | An App Store Connect API key (the contents of the `.p8`), Developer role |
| `NOTARY_KEY_ID` | That key's ID |
| `NOTARY_ISSUER_ID` | The issuer ID shown above the keys in App Store Connect |

Whoever can run this workflow can ship a signed update to everyone, so keep write
access to the repository narrow.

## A release reaches everyone

Every copy of Reach with **Update Automatically** on installs a published release
within about six hours, without asking. So:

- Try the build on two Macs before publishing. `DRAFT=1` exists for this.
- The file must stay named `Reach.zip`, and the version must be higher than the last.
  Copies in the field ignore anything else.
- Drafts and pre-releases aren't picked up.
- If a release turns out bad, publish a fixed one with a higher version. Deleting the
  bad release stops further installs but doesn't roll anyone back.

To watch a copy update without publishing anything, point it at a feed of your own:

```sh
open -n --env REACH_UPDATE_FEED=file:///path/to/latest.json /Applications/Reach.app
```

where `latest.json` has the shape of GitHub's answer:
`{"tag_name": "v1.2.3", "assets": [{"name": "Reach.zip", "browser_download_url": "file:///path/to/Reach.zip"}]}`.

## Versions

`MAJOR.MINOR.PATCH`. Raise the minor version when the wire format changes, since
Macs on different sides of that change can't talk to each other, and say so in the
release notes.

## Keep the same certificate

macOS ties the Accessibility and Input Monitoring grants to who signed the app. As
long as releases are signed with the same Developer ID, people keep their permissions
when they update. Change it and everyone has to allow Reach again.

It's also what updates are checked against. A release signed with another
certificate, or with another bundle identifier, is refused by every copy already out
there, and they'd have to be replaced by hand.
