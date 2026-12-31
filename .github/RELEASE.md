# Developer ID distribution

[Build Leaf](https://github.com/FradSer/Leaf/actions/workflows/build.yml) builds the arm64 macOS app with identifier `leaf.frad.me`. Normal pushes to main and pull requests targeting main use read-only access. The sandbox archive is a test build. Mac App Store submission requires a separate distribution identity and provisioning process.

The Xcode 27 runner checks the CLI, runs the Swift suite in Debug and Release, and builds both archives. A second runner on macOS 26 downloads those archives, opens six temporary documents in the packaged app and runs the Release suite from the extracted source. Signing waits for every discovered test to finish and for the app to pass editing, line indexing, undo and Markdown preview checks. The job summary and measurements artifact contain one sample per file on a shared runner. For performance comparisons, repeat the measurements on the same Mac.

Use Xcode 27 for Debug builds. On macOS 26.7.3 with Xcode 26.3, 26.4.1 or 26.6, an unoptimized Swift override of `NSTextContentStorage.enumerateTextElements` can leave the TextKit viewport empty even when it delegates to AppKit. The macOS 26 job uses the same optimization mode as the distributed app. Both runners execute the full test suite.

## Approve a release

The public workflow has read-only repository permissions and no Apple credentials. After a successful main build, review the commit, the tests and the **Release inputs** in its summary. Signing runs in the maintainer's private macOS release repository.

1. Select project `Leaf` and enter the source run ID and full commit hash. Only trusted main builds qualify. The private workflow checks the registered repository, workflow, run attempt, test results, checksums and exact bundle ID.
2. Choose `check` to validate the input, `notarize` for a verified distribution archive or `draft` to stage a private release. Signing uses a fresh hosted Mac, hardened runtime and a secure timestamp. Apple must accept the submission. The runner staples the ticket and verifies a fresh extraction with Gatekeeper.
3. Review the verified archive before creating the project draft. A published tag must never be overwritten. Public release and website publication remain explicit steps.

Rebuild expired inputs. No Apple signing or notarization secrets belong in this repository.

## Sign an Actions build on a trusted Mac

Keep the signing identity in Keychain. This path needs GitHub CLI access to the repository, the SHA-256 fingerprint of the signing certificate in `DEVELOPER_ID_SHA256` (defaults to the private release environment for maintainers) and an unlocked Developer ID Application identity. It requires no certificate export, GitHub signing secrets or self-hosted runner.

Review the full commit and its successful **Build Leaf** run on `main`. From a trusted checkout, use the numeric run ID and the 40-character commit SHA. Run one command for the desired output.

```sh
Tools/Sign-GitHub-Build.command RUN_ID COMMIT_SHA --sign-only
Tools/Sign-GitHub-Build.command RUN_ID COMMIT_SHA --keychain NOTARY_PROFILE
```

The helper checks the workflow, commit, attempt and GitHub artifact digest before unpacking. It signs the tested app without running code from the downloaded archive. The manual command authorizes signing on this Mac. Hosted signing is independent of this optional local path.

The first command writes a verified `*-signed.zip` and checksums in `build/release-*/signed/`. Keep this intermediate build private until notarization. The second signs and notarizes on a Mac with both the identity and an existing `notarytool` profile, then verifies the stapled archive in `build/release-*/distribution/`. Neither command publishes a release.
