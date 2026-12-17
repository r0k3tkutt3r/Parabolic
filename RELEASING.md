# Releasing

Publish a GitHub release and installed copies of Parabolic offer it as an update within a day, or at once through Parabolic > Check for Updates.

```sh
gh release create v0.1.1 --generate-notes --latest=false
```

`--latest=false` keeps the previous release as the one installed copies read until this one's build has uploaded its appcast; the workflow then marks it latest. A release whose build fails never reaches users.

The tag sets the version, so `v0.1.1` ships as 0.1.1. Sparkle compares the build number, which the script sets to the same value, so every tag must be higher than the last.

## What the workflow does

`.github/workflows/release.yml` runs when a release is published. It calls `scripts/release.sh <version> <out-dir>`, which:

1. builds and archives the Release configuration with that version,
2. when the Developer ID secrets are set, signs it with Developer ID, notarizes it and staples the ticket (otherwise it is ad-hoc signed),
3. zips it as `Parabolic-<version>.zip`,
4. runs Sparkle's `generate_appcast`, which signs the zip with the EdDSA key and writes `appcast.xml`.

The workflow then uploads both files to the release and marks it latest. Installed apps read `https://github.com/r0k3tkutt3r/Parabolic/releases/latest/download/appcast.xml`, which points at the release marked latest.

The feed URL only works for people without a GitHub login if the repository is public.

## Secrets

Add each under Settings > Secrets and variables > Actions, or with `gh secret set <NAME>`.

| Secret | What it is |
| --- | --- |
| `DEVELOPER_ID_CERT_P12` | Your "Developer ID Application" certificate and private key, exported from Keychain Access as a .p12, then `base64 -i cert.p12 \| gh secret set DEVELOPER_ID_CERT_P12` |
| `DEVELOPER_ID_CERT_PASSWORD` | The password you chose when exporting that .p12 |
| `APPLE_ID` | The Apple ID email of your developer account |
| `APPLE_TEAM_ID` | The 10-character team ID, under Membership details at developer.apple.com/account |
| `APPLE_APP_PASSWORD` | An app-specific password, made at account.apple.com under Sign-In and Security |
| `SPARKLE_ED_PRIVATE_KEY` | The EdDSA private key that matches `SUPublicEDKey` in `project.yml` |

Export the Sparkle key from the keychain, upload it, and delete the file:

```sh
build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account dev.parabolic.Parabolic -x key.txt
gh secret set SPARKLE_ED_PRIVATE_KEY < key.txt
rm key.txt
```

The workflow fails if `SPARKLE_ED_PRIVATE_KEY` is empty. If the Developer ID secrets are empty, it still releases, but the app is ad-hoc signed and not notarized, so Gatekeeper blocks it on other Macs. The key lives in your login keychain under the account `dev.parabolic.Parabolic`. Losing it means installed copies can never update again, so keep a backup.

## Test an update locally

Build two versions that look for their updates on localhost. Each run needs the Sparkle key in your keychain, or `SPARKLE_ED_PRIVATE_KEY` set.

```sh
export SPARKLE_FEED_URL=http://127.0.0.1:8765/appcast.xml
scripts/release.sh 0.1.0 /tmp/rel-0.1.0
scripts/release.sh 0.1.1 /tmp/rel-0.1.1
```

Unzip `/tmp/rel-0.1.0/Parabolic-0.1.0.zip` to somewhere writable and open it. Serve the newer release from the directory the feed URL names:

```sh
cd /tmp/rel-0.1.1 && python3 -m http.server 8765
```

Choose Parabolic > Check for Updates in the old copy. It offers 0.1.1, installs it and relaunches.

Debug builds from `make run` skip the daily check on purpose, so they never replace themselves. Check for Updates still works in them.
