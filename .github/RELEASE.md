# Developer ID distribution

[Build Leaf](https://github.com/FradSer/Leaf/actions/workflows/build.yml) builds the arm64 macOS app with identifier `leaf.frad.me`. Normal pushes to main and pull requests targeting main use read-only access. The sandbox archive is a test build. Mac App Store submission requires a separate distribution identity and provisioning process.

The Xcode 27 runner checks the CLI, runs the Swift suite in Debug and Release, and builds both archives. A second runner on macOS 26 downloads those archives, opens six temporary documents in the packaged app and runs the Release suite from the extracted source. Signing waits for every discovered test to finish and for the app to pass editing, line indexing, undo and Markdown preview checks. The job summary and measurements artifact contain one sample per file on a shared runner. For performance comparisons, repeat the measurements on the same Mac.

Use Xcode 27 for Debug builds. On macOS 26.7.3 with Xcode 26.3, 26.4.1 or 26.6, an unoptimized Swift override of `NSTextContentStorage.enumerateTextElements` can leave the TextKit viewport empty even when it delegates to AppKit. The macOS 26 job uses the same optimization mode as the distributed app. Both runners execute the full test suite.

## Sign an Actions build on a trusted Mac

Keep the signing identity in Keychain. This path needs GitHub CLI access to the repository, the public `DEVELOPER_ID_SHA256` environment variable below and an unlocked Developer ID Application identity. It requires no certificate export, GitHub signing secrets or self-hosted runner.

Review the full commit and its successful **Build Leaf** run on `main`. From a trusted checkout, use the numeric run ID and the 40-character commit SHA. Run one command for the desired output.

```sh
Tools/Sign-GitHub-Build.command RUN_ID COMMIT_SHA --sign-only
Tools/Sign-GitHub-Build.command RUN_ID COMMIT_SHA --keychain NOTARY_PROFILE
```

The helper checks the workflow, commit, attempt and GitHub artifact digest before unpacking. It signs the tested app without running code from the downloaded archive. The manual command authorizes signing on this Mac. The GitHub environment approval applies to hosted signing only.

The first command writes a verified `*-signed.zip` and checksums in `build/release-*/signed/`. Keep this intermediate build private until notarization. The second signs and notarizes on a Mac with both the identity and an existing `notarytool` profile, then verifies the stapled archive in `build/release-*/distribution/`. Neither command publishes a release.

## Notarize a signed draft without a personal Mac

Use [Notarize signed Leaf](https://github.com/FradSer/Leaf/actions/workflows/notarize.yml) on `main`. The owner supplies the version without `v` and the signed ZIP’s SHA-256 from the signing machine. The draft must be named `vVERSION` and contain `Leaf-VERSION-arm64-signed.zip`. Keep the app private while testing.

- `check` verifies the draft, hash, bundle ID, version and package layout on Ubuntu. It exercises the API client offline without using Apple credentials. This checks the bytes against the signing receipt. It cannot replace the original Developer ID check.
- `notarize` uses only Ubuntu. After approval, it uploads the exact ZIP using [Apple’s Notary API](https://developer.apple.com/documentation/notaryapi/submitting-software-for-notarization-over-the-web), then checks the submission ID, verdict and archive hash in Apple's log. It needs only the three App Store Connect secrets below. The app signing key stays on the signing Mac.
- `notarize-and-staple` also uses an ephemeral GitHub macOS runner after acceptance. It verifies the pinned Developer ID, staples the ticket to the app and verifies a new ZIP with Gatekeeper. It adds the final ZIP and `SHA256SUMS-notarized` to the draft without replacing existing files or publishing. Review the files and remove intermediate assets before public distribution.

Save the Apple submission ID from the job summary. To resume a pending submission or staple an accepted one, run the workflow again with the same version, SHA-256 and submission ID. This skips upload. Only use a submission ID after the upload has completed.

## GitHub environment setup

In [Settings → Environments](https://github.com/FradSer/Leaf/settings/environments), open `release`. Allow only the `main` branch, require owner approval, and disable administrator bypass. Keep the inputs below in this environment. Repository-wide secrets would also be available to unrelated workflows.

| Environment secret | Value |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | Hosted signing only. Base64 of a password-protected PKCS#12 export of the single Developer ID Application identity, including its private key |
| `DEVELOPER_ID_P12_PASSWORD` | Hosted signing only. Password set when exporting that file |
| `APP_STORE_CONNECT_KEY_ID` | Key ID of a dedicated App Store Connect team API key with access to notarization |
| `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID of the team key |
| `APP_STORE_CONNECT_KEY_P8` | Full contents of the matching .p8 file, including the first and last lines |

Create a dedicated [team key](https://developer.apple.com/help/app-store-connect/get-started/app-store-connect-api/) with the Developer role for the signing team. Save the private key securely when downloading it. To retain an existing Base64 configuration, use `APP_STORE_CONNECT_KEY_P8_BASE64` instead of the raw P8 secret. Only configure one format.

For fully hosted signing of new builds, on the Mac that holds the identity, select it in Keychain Access → My Certificates. Confirm the disclosure triangle reveals a private key before exporting. For the .p12 file, run `base64 -i /path/to/file | pbcopy` locally, paste into the corresponding environment secret, then clear the clipboard with `pbcopy </dev/null`. Keep these files outside the repository.

The environment **variable** `DEVELOPER_ID_SHA256` pins the public certificate. When rotating certificates, replace it with the 64 hexadecimal characters from `shasum -a 256 /path/to/developerID_application.cer` for the DER certificate. This value has no spaces or colons. See [GitHub’s signing guide](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) and [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

## Run a build

1. Check the version and build number in `Resources/Info.plist`. In **Actions → Build Leaf → Run workflow**, select `main` and one output.
   - `build` uploads two ad hoc app ZIPs, source and SHA256SUMS. No approval or Apple credentials are required.
   - `notarize` adds an artifact containing the notarized app ZIP, source and new checksums.
   - `draft` also attaches those three files to a new draft release for this commit. Choose a version without an existing tag or release.
2. For either distribution option, review the exact commit, including workflow changes, before approving the `release` deployment. The signing job checks the SHA-256 manifest from the build job on a fresh macOS runner. Only the signing step receives the environment secrets. It signs the tested app with hardened runtime and a secure timestamp, checks the certificate, submits to Apple, staples the ticket and checks the unzipped app with macOS distribution policy.
3. Download the artifact, unpack the outer archive and run `shasum -a 256 -c SHA256SUMS` in that directory. For a draft, review the notes and publish manually when ready.

The workflow stops if an input is missing, the certificate differs, or notarization or verification fails. It never promotes a test package to a release. The separate draft job has write access to repository contents and receives no signing secrets.
