# ADR 0002: Ephemeral code signing and scoped secret injection

- Status: Accepted
- Date: 2026-12-29
- Deciders: Mobile Platform / DevSecOps
- Related: [ADR 0001](0001-macos-runners-strategy.md), [ADR 0003](0003-reusable-workflows-over-yaml-copy.md)

## Context

Mobile release credentials are high-value, long-lived secrets: Apple distribution certificates and provisioning profiles, an App Store Connect API key, the Android upload keystore, a Google Play service account key, and tokens that unlock the encrypted signing assets. A single leaked `.p12`, `.mobileprovision`, `.jks`, `.p8`, or Play JSON key can let an attacker sign and distribute malware under the organization's identity.

The Golden Path needs a model that works on GitHub-hosted ephemeral runners and remains safe if a team later uses a self-hosted Apple Silicon pool. Static keychains and preinstalled signing material on persistent machines violate that requirement: they survive jobs, are readable by any job scheduled on the host, drift from the source of truth, and turn one compromised build into a permanent credential theft.

Constraints:

- No certificate, provisioning profile, private key, keystore, or store key file may live in the application repository or in this Golden Path repository.
- Pull request jobs must never receive release signing secrets.
- Live releases must be gated by a protected GitHub environment.
- Dry-run releases must work with zero Apple or Google credentials.
- Certificate and profile creation remains a human-controlled operation, not something a CI job does on every build.

## Decision

### 1. Credentials are injected only into the release job

The release reusable workflow runs in a GitHub environment (default `production`) with required reviewers and a branch policy allowing only `main`. The `release` job declares `environment: ${{ inputs.environment }}`; without approval, the job cannot read environment secrets.

The PR reusable workflow declares only `contents: read` and `pull-requests: read` (the latter lets Gitleaks list pull-request commits through the API) and receives no signing secrets. Its jobs run on pull requests and never reference the signing environment.

Signing secrets are passed to the semantic-release step only when the release is live:

```yaml
ASC_KEY_CONTENT: ${{ !inputs.dry-run && secrets.ASC_KEY_CONTENT || '' }}
```

In dry-run mode the expression evaluates to an empty string rather than the secret. Dry-runs still need `contents: write` because semantic-release verifies push permission, but they do not receive signing material, create a tag, publish a GitHub release, upload artifacts, or call a store.

### 2. iOS: Match read-only into an ephemeral keychain

The `beta_ios` lane in [fastlane/Fastfile](../../fastlane/Fastfile):

1. Requires `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_CONTENT`, `MATCH_GIT_URL`, `MATCH_PASSWORD`, `IOS_SCHEME`, `IOS_BUNDLE_ID`, and `APPLE_TEAM_ID`. It fails before signing if any are missing or if the SemVer version is invalid.
2. Creates a Team API key in memory with `app_store_connect_api_key`. The key is a Team Key because provisioning endpoints require one, and `.p8` content is never written to the repository ([Fastlane App Store Connect API](https://docs.fastlane.tools/app-store-connect-api/)).
3. Creates a per-job keychain with a random name and 256-bit random password. It is not the default keychain, is unlocked for the job, and is deleted in an `ensure` block even when the build or upload fails.
4. Calls `sync_code_signing` (Match alias) with `readonly: true`, `type: appstore`, and the App Store Connect API key. CI can read encrypted certificates and profiles from the Match repository, but cannot create, revoke, or overwrite signing assets ([Fastlane match](https://docs.fastlane.tools/actions/match/)).
5. Builds the IPA with `MARKETING_VERSION`, `CURRENT_PROJECT_VERSION`, `DEVELOPMENT_TEAM`, manual signing, and the Match profile specifier passed on the `xcodebuild` command line, plus an explicit gym `export_options` profile mapping. The profile name defaults to `match AppStore <IOS_BUNDLE_ID>` and can be overridden with `IOS_PROVISIONING_PROFILE_SPECIFIER`; no profile file or UUID is embedded in the Xcode project, and the pipeline never commits version bumps back to the app repository.
6. Uploads to TestFlight and distributes to testers. Internal distribution is the default. External distribution requires `TESTFLIGHT_DISTRIBUTE_EXTERNAL=true` plus `TESTFLIGHT_GROUPS`; setting only the flag fails before signing. `TESTFLIGHT_SKIP_WAITING=true` is an explicit upload-only escape hatch that skips processing and distribution to save runner minutes.
7. Deletes the ephemeral keychain. Deleting it on failure is defense in depth even though GitHub-hosted runners are destroyed after the job.

Match stores encrypted signing assets in a separate private Git repository. CI authenticates with a read-only fine-grained token passed as `MATCH_GIT_BASIC_AUTHORIZATION` (base64 of `username:token`). Certificate creation and renewal happen on a trusted maintainer workstation or a separately approved maintainer workflow, never in the pull-request pipeline. `MATCH_GIT_URL` is non-secret configuration and lives in repository variables; `MATCH_PASSWORD` and the Git authorization header are secrets.

### 3. Android: Materialize the keystore briefly, sign from environment variables

The release workflow decodes `ANDROID_KEYSTORE_BASE64` into `${RUNNER_TEMP}/release-keystore.jks` with `umask 077` and mode `600`, exposes only its path as `ANDROID_KEYSTORE_PATH`, and removes the file in an `always()` step. The keystore never exists inside the checked-out workspace.

The app's Gradle configuration reads `ANDROID_KEYSTORE_PATH`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, and `ANDROID_KEY_PASSWORD` from the environment. It must not read a checked-in `key.properties` or a keystore file path committed to Git. The [onboarding guide](../onboarding.md#android-signing-and-versioning) contains a Kotlin DSL example.

The `beta_android` lane:

- Requires all signing variables, the package name, and the Play service account key.
- Accepts the service account key as raw JSON or base64-encoded JSON. Base64 is recommended because a single-line secret redacts more reliably in logs.
- Validates that the key parses as JSON before running Gradle.
- Passes `-PversionName` and `-PversionCode` to Gradle. The derived version code is `major * 1_000_000 + minor * 1_000 + patch`, with `ANDROID_VERSION_CODE` as an override.
- Uploads the signed AAB to the Play `internal` track by default through `upload_to_play_store` ([Fastlane supply](https://docs.fastlane.tools/actions/supply/)).

The Play service account is granted access only to the application and release tracks it needs. Fastlane's documentation describes creating the service account and inviting it to the Play Console. Prefer a dedicated service account per app or environment over a shared organization-wide key.

### 4. Secret representation and scope

| Secret | Where it lives | Scope and handling |
| --- | --- | --- |
| `ASC_KEY_ID`, `ASC_ISSUER_ID` | `production` environment secrets | Identifiers are treated as secrets for simplicity; Team API key with the minimum role that can read provisioning and upload TestFlight builds |
| `ASC_KEY_CONTENT` | `production` environment secret | `.p8` content, raw PEM or base64; base64 recommended for redaction and single-line handling |
| `MATCH_PASSWORD` | `production` environment secret | Decrypts the Match Git repository |
| `MATCH_GIT_BASIC_AUTHORIZATION` | `production` environment secret | Base64 of `username:token`; token limited to read access on the Match repository |
| `ANDROID_KEYSTORE_BASE64` | `production` environment secret | Base64 of the upload keystore; decoded only into `$RUNNER_TEMP` |
| `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` | `production` environment secrets | Upload-key credentials |
| `GOOGLE_PLAY_JSON_KEY` | `production` environment secret | Service account JSON, raw or base64; base64 recommended. Enable Play App Signing and restrict the account to the needed app and track permissions |
| `RELEASE_TOKEN` | Optional environment or repository secret | Only needed when tags or GitHub Releases created by the pipeline must trigger downstream workflows; otherwise use `GITHUB_TOKEN` |
| `GITLEAKS_LICENSE` | Optional organization or repository secret | Required by Gitleaks for organizations; not a signing credential |

GitHub recommends storing secrets in environments with required reviewers and using least-privilege tokens ([GitHub secure use reference](https://docs.github.com/en/actions/reference/security/secure-use)). The Golden Path follows that model: release secrets live in the protected environment, not at repository scope where every write-capable workflow could read them.

Base64 is an encoding, not encryption. It is used only to move binary or multi-line material through a secret store safely. The underlying value retains the same sensitivity.

### 5. Rotation and incident response

- Rotate all store API keys, tokens, and passwords on a defined schedule and immediately when a maintainer leaves or a device is lost.
- Rotate the App Store Connect API key in App Store Connect, then update `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_KEY_CONTENT` together. Revoke the old key after the new live release succeeds.
- Rotate Apple certificates and provisioning profiles before expiry; the next live job pulls them with `readonly: true`. Changing `MATCH_PASSWORD` requires re-encrypting the Match repository with Fastlane tooling before updating the secret.
- Treat the Android upload keystore as recoverable but critical. Keep an offline encrypted backup, enable Play App Signing, and reset the upload key through Play Console if it is lost or exposed. Rotating the app signing key itself follows Google's Play App Signing process, not a CI setting.
- Rotate Google Cloud service account keys in Google Cloud IAM, delete the old key, then update `GOOGLE_PLAY_JSON_KEY`. Workload Identity Federation is a future hardening option that removes the long-lived JSON key entirely.
- Set expiry dates on personal access tokens and grant them only the scopes required by their purpose.
- If a credential is exposed: revoke or rotate it first, remove it from logs and Git history, assess store activity, and follow the organization's incident process. Deleting the commit is not sufficient once a secret has been pushed.

## Alternatives considered

### Static keychain and preinstalled signing assets

Store certificates and provisioning profiles on a persistent self-hosted Mac or bake them into a runner image.

Rejected: it turns every job on that host into a credential-access path, defeats ephemeral runners, drifts from the source of truth, and complicates revocation. It creates a permanent high-value target to save seconds per job.

### Signing files stored directly as base64 GitHub secrets

Put the `.p12`, `.mobileprovision`, keystore, and Play JSON into GitHub secrets individually.

Rejected as the default: it works for a single app in an emergency, but it has no shared lifecycle for profile expiry or certificate renewal, duplicates data across repositories, and makes multi-app or multi-team rotation error-prone. Match provides one encrypted, versioned source of truth.

### Let CI write to Match or generate certificates on demand

Run Match with `readonly: false`, or run `cert` and `sigh` inside the release lane.

Rejected: CI could mint, revoke, or overwrite certificates and profiles, and a compromised workflow or dependency would gain Apple Developer Portal mutation rights. Signing asset mutation belongs to a trusted maintainer workflow or workstation.

### Managed cloud signing / HSM-backed keys

Use a managed signing service or hardware-backed key store so private keys never enter the runner.

This is a reasonable future upgrade for organizations with stricter assurance requirements. It is out of scope for the Golden Path because it adds a commercial dependency and changes the Fastlane build/sign integration. The environment-gated secret model remains compatible with migrating to it later.

## Consequences

### Positive

- No signing material is stored in the application or Golden Path repositories.
- PR jobs cannot read release credentials.
- GitHub-hosted jobs start with no persistent keychain or keystore; self-hosted Tart jobs get the same ephemeral behavior by construction.
- CI cannot mutate signing assets because Match runs read-only.
- Dry-runs require no store credentials and are safe to run on day one.
- Rotation is centralized in GitHub environments and store consoles.

### Negative

- Teams must operate a Match repository, App Store Connect Team key, Play service account, and GitHub environment protections.
- Ephemeral keychain and keystore materialization adds a small amount of time per release.
- Store API keys remain long-lived secrets; environment approvals, least privilege, and rotation are mandatory controls, not optional hardening.
- A compromised protected workflow or GitHub environment can still misuse the secrets it is allowed to read. Repository rulesets, CODEOWNERS review on workflow changes, action SHA pinning, and environment approvals are part of the signing boundary.

## References

- [Fastlane match](https://docs.fastlane.tools/actions/match/)
- [Fastlane App Store Connect API](https://docs.fastlane.tools/app-store-connect-api/)
- [Fastlane supply](https://docs.fastlane.tools/actions/supply/)
- [GitHub secure use reference](https://docs.github.com/en/actions/reference/security/secure-use)
- [Using secrets in GitHub Actions](https://docs.github.com/actions/security-guides/using-secrets-in-github-actions)
