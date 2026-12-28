# Release runbook

How to ship a new version of Reolens. As of 0.8.0 Reolens ships **only
through the App Store / TestFlight**, for iPhone, iPad, and Mac, under one
multiplatform App Store Connect record (bundle id `com.reolens.Reolens`). The
old macOS Developer-ID DMG + Sparkle + Homebrew path is retired — see git
history before 0.8.0 if you need it.

Total time once set up: ~5 minutes of human attention + ~10 minutes of CI.

## One-time setup

The per-platform App Store Connect / Developer-portal setup (App IDs,
capabilities, certs, the app record) lives in the platform runbooks — do these
once:

- **iOS / iPadOS:** [`IOS_RELEASE.md`](IOS_RELEASE.md)
- **macOS:** [`MAC_RELEASE.md`](MAC_RELEASE.md)

**Apple TV** shares the app record, bundle id, API key and Apple Distribution
cert. Do these once, by hand, before the first tag that uploads it:

1. In App Store Connect > Reolens, add the **tvOS** platform (the API key
   can't). Missed: the Apple TV upload may fail.
2. In developer.apple.com > Identifiers > `com.reolens.Reolens`, confirm that
   iCloud is on with container `iCloud.com.reolens.Reolens`. Missed: the Apple
   TV archive fails to sign. If you had to change anything there, Apple marks
   the App ID's profiles invalid, the iPhone and Mac ones too. Delete the old
   Reolens profiles before the next tag: `Scripts/asc_list_profiles.py` lists
   them, and `--delete <profile-id>` removes one. It needs the first four lines
   of the block below.

Then check signing on your Mac. It needs the **Apple Distribution** identity in
your login keychain, and `pyjwt` and `cryptography` for `python3`. A virtual
environment, as in the release job, keeps them out of the system's Python:

```sh
python3 -m venv /tmp/ascvenv && source /tmp/ascvenv/bin/activate
pip install pyjwt cryptography
export AC_API_KEY_ID="<key ID>" AC_API_ISSUER_ID="<issuer ID>"
export AC_API_KEY_P8_PATH="/path/to/AuthKey_<ID>.p8"
./Scripts/build-tvos.sh archive
codesign -d --entitlements - build-tvos/ReolensTVOS.xcarchive/Products/Applications/Reolens.app
```

The first run creates the tvOS profile. In the `codesign` output, look for
`CloudKit` and the container name.

GitHub secrets the release workflow needs (all already configured):

| Secret / var | Used for |
|---|---|
| `AC_API_KEY_ID`, `AC_API_ISSUER_ID`, `AC_API_KEY_P8_BASE64` | App Store Connect API key (**Admin** role — creates/refreshes profiles + uploads) |
| `IOS_DIST_CERT_P12_BASE64`, `IOS_DIST_CERT_PASSWORD` | Apple Distribution cert — signs the iOS `.ipa` **and** the macOS `.app` |
| `MAC_INSTALLER_CERT_P12_BASE64`, `MAC_INSTALLER_CERT_PASSWORD` | 3rd Party Mac Developer Installer cert — signs the macOS `.pkg` |
| `KEYCHAIN_PASSWORD` | temporary CI keychain |
| `vars.TEAM_ID` | Apple Developer team id (`5M9UT7VQ8Q`) |

The landing page at `reolens.io` is GitHub Pages from `/docs` (repo Settings →
Pages → `main` `/docs`, custom domain `reolens.io`). DNS is at Cloudflare and
`reolens.io` points at Cloudflare, which forwards to GitHub Pages; it does not
point at GitHub directly.

## Per-release checklist

### 1. Pre-flight

- [ ] **Tests green on `main`** — [CI badge](https://github.com/jestatsio/reolens/actions/workflows/ci.yml). Local sanity:
  ```sh
  swift test
  bash Scripts/check-versions.sh   # macOS + iOS marketing versions match (AGENTS.md §13)
  bash Scripts/coverage-gate.sh    # baselines in Scripts/coverage-baselines.txt (AGENTS.md §12)
  ```
- [ ] **Smoke-launch the local Mac build** (ad-hoc, no signing):
  ```sh
  ./Scripts/build-app.sh && ./Reolens.app/Contents/MacOS/Reolens --smoke-test
  ```
- [ ] **Build the App Store targets locally** — the first 0.9.0 tag died here
  (`ReolensMac` missing a dependency that `swift build` never exercised):
  ```sh
  cd AppiOS && xcodegen generate && cd ..
  xcodebuild -project AppiOS/ReolensiOS.xcodeproj -scheme ReolensMac \
    -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
  xcodebuild -project AppiOS/ReolensiOS.xcodeproj -scheme ReolensiOS \
    -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
  xcodebuild -project AppiOS/ReolensiOS.xcodeproj -scheme ReolensTVOS \
    -destination 'generic/platform=tvOS' CODE_SIGNING_ALLOWED=NO build
  ```

### 2. Bump the version

`MARKETING_VERSION` must match across every target — `check-versions.sh` blocks
the release if they diverge (AGENTS.md §13). Edit, regenerate, verify:

- [ ] `App/Info.plist` → `CFBundleShortVersionString` (the reference).
- [ ] `AppiOS/project.yml` → every `MARKETING_VERSION` (iOS, Widgets,
  Notification Service, tvOS, `ReolensMac`, `ReolensMacWidgets`,
  `ReolensMacNotificationService`, Watch)
  **and** every literal `info.properties.CFBundleShortVersionString`.
- [ ] Regenerate the committed plists: `cd AppiOS && xcodegen generate`.
- [ ] `bash Scripts/check-versions.sh` → green.
- [ ] **CHANGELOG.md** — add the new version section + the compare-link at the
  bottom.
- [ ] Commit as `chore(release): bump to X.Y.Z` (via PR — `main` is protected).

> Build numbers (`CFBundleVersion`) are **not** hand-bumped — every target's
> `CFBundleVersion` is `$(CURRENT_PROJECT_VERSION)`, and CI stamps that with
> `${{ github.run_number }}` so each upload is unique and increasing.

### 3. Cut the release

```sh
git checkout main && git pull
git tag vX.Y.Z && git push origin vX.Y.Z
```

**Test builds** use `vX.Y.Z-beta.1`, `-beta.2`, and so on. They upload to
TestFlight like a final tag but make no GitHub Release. The version comes from
the files, so bump them to `X.Y.Z` first; every run gets a higher build number.
The workflow stops on any other kind of tag, and on a tag whose number differs
from the files.

Tag only commits that contain these tag checks: GitHub runs the workflow file of
the tagged commit, and an older one publishes the release at once. Start manual
runs from `main`.

If one job fails, use **Re-run failed jobs**, never **Re-run all jobs**. If that
can't work, start the workflow by hand with the same tag: it gets a new build
number.

**Never rerun the workflow for a published tag**, and don't start it by hand
with one: it can rewrite the release text and replace the CLI download with a new
build, and a run started by hand also uploads new builds to App Store Connect.

The tag fires [`.github/workflows/release.yml`](../.github/workflows/release.yml),
five jobs:

1. **`mac-testflight`** — archives `ReolensMac`, exports a signed `.pkg`,
   uploads via `xcrun altool --type macos`.
2. **`ios-testflight`** — archives `ReolensiOS`, exports a signed `.ipa`,
   uploads to TestFlight.
3. **`tvos-testflight`** — the same for `ReolensTVOS` (Apple TV). Nothing
   waits for it: if it fails, iPhone, Mac and the GitHub Release still ship.
4. **`cli`** (0.10.0) — builds the Apple silicon `reolens-cli` tarball via
   `Scripts/build-cli.sh` (ad-hoc signed until a Developer ID cert exists).
5. **`github-release`** — after `mac-testflight`, `ios-testflight` and `cli`
   succeed, creates a **draft** GitHub Release for the tag with the CLI tarball
   attached (the apps themselves live on the App Store). Skipped for a tag with
   a `-`.

### 4. Post-release

- [ ] Both builds process on App Store Connect (~10–30 min), then appear in
  **TestFlight** under the one app (iOS + macOS sections).
- [ ] Check the `tvos-testflight` job too; a GitHub Release doesn't mean it
  passed. A green job only means the upload worked: the build must also appear
  under **tvOS** in TestFlight.
- [ ] Answer the encryption (export compliance) question for each new build,
  the Apple TV one too: no app sets `ITSAppUsesNonExemptEncryption`.
- [ ] Check that no TestFlight group with automatic distribution gets the Apple
  TV build. Don't invite testers to the Apple TV build until iPhone and Mac can
  share cameras with it: until then it finds none.
- [ ] Invite testers if needed (internal = instant; external = one-time Beta
  App Review on the first build).
- [ ] When ready for the public App Store, submit the build for review from the
  App Store tab (separate from TestFlight).
- [ ] Confirm the draft GitHub Release for `vX.Y.Z` exists, with the
  `reolens-cli-X.Y.Z-macos-arm64.tar.gz` asset attached.
- [ ] On launch day, once the App Store versions are live, publish it: GitHub →
  Releases → the draft → Edit → check the text → **Publish release**. The text
  names all five platforms; fix it if one isn't shipping.

## Rolling back

There's no DMG/appcast to yank anymore — rollback is App-Store-shaped:

- **On TestFlight:** expire the bad build (TestFlight → the build → Expire) so
  testers stop getting it; the previous build stays installable.
- **On the App Store:** you can't un-publish an approved version, and Apple
  won't let users downgrade. Ship a higher version with the fix — cut a
  `vX.Y.Z+1` patch through the normal flow. That's almost always the right
  call.
- The bad **GitHub Release** can be deleted in the GitHub UI if you want it off
  the releases page.

## Where things live

- Version bump targets: [`AppiOS/project.yml`](../AppiOS/project.yml), `App/Info.plist`
- Version gate: [`Scripts/check-versions.sh`](../Scripts/check-versions.sh)
- CI: [`.github/workflows/release.yml`](../.github/workflows/release.yml)
- Platform setup: [`IOS_RELEASE.md`](IOS_RELEASE.md), [`MAC_RELEASE.md`](MAC_RELEASE.md)
- Apple TV build and upload: [`Scripts/build-tvos.sh`](../Scripts/build-tvos.sh)

---

*Historical per-version manual-QA checklists (0.5.0–0.6.3) were retired from
this runbook in 0.8.0; find them in git history if needed.*
