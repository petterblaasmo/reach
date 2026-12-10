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

## Versions

`MAJOR.MINOR.PATCH`. Raise the minor version when the wire format changes, since
Macs on different sides of that change can't talk to each other, and say so in the
release notes.

## Keep the same certificate

macOS ties the Accessibility and Input Monitoring grants to who signed the app. As
long as releases are signed with the same Developer ID, people keep their permissions
when they update. Change it and everyone has to allow Reach again.
