# Releasing PageBay

Everything runs locally on one Mac: no CI secrets. Build and sign here, upload by hand to
admin.dangkhoabach.vn, and Sparkle inside the installed app picks the new version up from
`updates.dangkhoabach.vn/pagebay/appcast.xml`.

Builds are signed with an **Apple Development** certificate (a free Personal Team, Team ID
`83829K9Z69`), not Developer ID, and are not notarized. On another Mac the first launch needs
System Settings › Privacy & Security › **Open Anyway**.

macOS ties the permission to read Desktop, Documents and Downloads to the signature. With the same
Team ID it stays from one release to the next, so `release.sh` refuses any other certificate. An
Apple Development certificate is valid for one year. Before it expires, make a new one in Xcode ›
Settings › Accounts › the Personal Team › Manage Certificates › **+ Apple Development**, and put its
name in `Local.xcconfig`.

## One-time setup

1. **Signing** — `Local.xcconfig` (gitignored) with `CODE_SIGN_IDENTITY = Apple Development: …`
   and `DEVELOPMENT_TEAM = 83829K9Z69`; see `Local.xcconfig.example`.
2. **Sparkle EdDSA key pair** — already generated under the `pagebay` Keychain account;
   `SUPublicEDKey` in `PageBayApp/Info.plist` is its public half. Only if it ever has to be
   regenerated (the first `release.sh` run downloads the tools):
   ```bash
   .sparkle-tools/2.11.1/bin/generate_keys --account pagebay
   ```
   `--account` is required: without it the tools fall back to the default account and sign with
   another app's key. A new key pair means every installed copy rejects the next update. The first
   signature makes macOS ask whether `sign_update` may use the key: **Always Allow**.
3. **Tools** — `brew install create-dmg cmake`.

## qpdf and libjpeg-turbo

They open files from anywhere, so a security fix in one of them is a reason for a release of its
own. Read their release notes before each release; how to move to a new version is in
[`ThirdParty/qpdf/README.md`](../ThirdParty/qpdf/README.md).

## Cutting a release

```bash
./scripts/release.sh
```

It runs `swift test` (Core) and the app tests, prompts for the version (Enter keeps the current
one) and writes it, with today's date, into `Info.plist`. Then: Release build (universal, temporary
DerivedData, qpdf included) → checks of the signatures, Hardened Runtime, Team ID, entitlements,
architectures and coverage code → one copy per chip (`ditto --arch`) → a real job run by the
helper inside each copy → a DMG and a Sparkle signature for each. Output lands in
`release-output/<version>/` (gitignored): a `.dmg` and `.sig` per chip, and the universal `.app` for
`scripts/install-local.sh`.

The version must be `MAJOR.MINOR.PATCH` and not lower than the current one, since Sparkle never
offers a lower one. If anything fails after the version was written, `Info.plist` is restored.
Commit the version change afterwards and tag that commit.

`./scripts/release.sh --trial` makes the same build with the same checks for this Mac only,
without a new version, a DMG or a signature.

The app tests run a Debug copy of PageBay as their host, with settings and folders of its own.

## Build settings worth knowing

- `Local.xcconfig` is the base configuration of both build configurations, so the build fails
  until it exists rather than silently picking an identity.
- `ENABLE_HARDENED_RUNTIME` is `YES` for Release only: Debug builds link the app through a
  generated `<App>.debug.dylib`, and a test host hangs under Hardened Runtime.
- `CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO` for Release: Xcode otherwise injects
  `get-task-allow` into Manual-signed builds.
- Entitlements: `app-sandbox` false and `cs.disable-library-validation` true, nothing else. The
  sandbox would not let the app write a new file beside the original; `pdfwork` and `qpdf`, which
  read the files, run in a sandbox of their own (`PageBayApp/Work/Helper.swift`). Library
  validation is lifted so that a build signed ad-hoc can still load Sparkle.
- `pdfwork` finds `PageBayCore.framework` through `@executable_path/../Frameworks`. A Debug build
  also finds it in the build folder, so only a release build shows when that path is wrong.
- **Sparkle is pinned to an exact version**, and `Package.resolved` is committed. Bumping it also
  means updating `SPARKLE_VERSION` and `SPARKLE_SHA256` in `release.sh`.

## Uploading a release

Go to **admin.dangkhoabach.vn → Apps**, use "Publish new app" for the first release (slug
`pagebay`) or "Republish" afterwards, tick macOS (Apple Silicon) and macOS (Intel), then upload:

| Platform | Installer file | Sparkle signature (.sig) |
|---|---|---|
| macOS (Apple Silicon) | `PageBay-<version>-AppleSilicon.dmg` | `PageBay-<version>-AppleSilicon.dmg.sig` |
| macOS (Intel) | `PageBay-<version>-Intel.dmg` | `PageBay-<version>-Intel.dmg.sig` |

Leave the Tauri-format "Updater bundle"/"Signature" fields empty. Compare the SHA-256 the script
printed with the uploaded file: the DMG and the signature are two separate fields, and a mismatch
makes every client reject the update.

## Tag and GitHub release

Tag the commit that set the version, never a later one, and publish a GitHub release from that tag:

```bash
git tag v<version> <commit>
git push origin v<version>
```

Title it `PageBay <version>`, write the notes in English with an Install paragraph (**Open
Anyway** on first launch) and each DMG's SHA-256, and attach the same two DMGs that went to the
admin panel. Check that the SHA-256 GitHub shows for each matches.

## Installing locally

```bash
./scripts/install-local.sh            # newest release-output/<version>
```

Quits the running copy, copies the `.app` into `/Applications` and launches it.
