# Adopt the Golden Path in 10 minutes

This guide takes an existing iOS or Android app repository to a green pull-request pipeline and a credential-free release dry-run. Live store publishing is the final opt-in step.

The path is deliberately dry-run first:

1. Copy a small set of versioned files into the app repository.
2. Wire the app to the documented environment variables and Fastlane lanes.
3. Add GitHub repository variables and a protected `production` environment.
4. Run local checks and a GitHub release dry-run with zero Apple or Google credentials.
5. Add store secrets, approve the environment, and flip `dry-run` to `false`.

## Before you start

You need:

- A GitHub repository with `main` as the release branch.
- A published Golden Path repository and a `v1` tag. If you use your own fork, replace `hermannpoilpre/mobile-ci-cd-golden-path` in both caller templates and create the tag:

  ```bash
  git tag v1
  git push origin v1
  ```

- Permission to configure repository variables, environments, and environment secrets.

Current scope:

| Platform | Pull-request checks | Release pipeline | Notes |
| --- | --- | --- | --- |
| Android | Yes | Yes: signed AAB to Play internal track | Gradle wrapper required |
| iOS | Yes | Yes: signed IPA to TestFlight | Xcode workspace/project, Appfile, Match repository, App Store Connect Team key |
| Flutter | Yes | Not first-class | PR checks run `flutter analyze`, `flutter test`, and `flutter build apk --debug`. Native release lanes do not wrap `flutter build`. See [Flutter](#flutter) before planning releases. |

Prerequisites for the app:

- Android: `./gradlew` is committed and executable, and JDK 21 is supported by the project. CI installs Java 21.
- iOS: an `.xcworkspace` or `.xcodeproj` with a shared scheme, a Podfile if CocoaPods is used, and Apple Developer access to create signing assets once.
- Flutter: `pubspec.yaml` and a lockfile.

## Step 1: Copy the Golden Path files (2 minutes)

From the root of the app repository, set `GOLDEN` to your local Golden Path checkout and copy only tracked files:

```bash
GOLDEN=/path/to/mobile-ci-cd-golden-path

mkdir -p fastlane scripts .github/workflows

cp "$GOLDEN/fastlane/Fastfile" \
   "$GOLDEN/fastlane/Gemfile" \
   "$GOLDEN/fastlane/Gemfile.lock" \
   fastlane/

cp "$GOLDEN/fastlane/Appfile.example" fastlane/Appfile.example
cp "$GOLDEN/scripts/check-mobile-hygiene.sh" scripts/
cp "$GOLDEN/templates/release.config.cjs" .
cp "$GOLDEN/templates/caller-pr.yml" .github/workflows/pr-checks.yml
cp "$GOLDEN/templates/caller-release.yml" .github/workflows/release.yml
```

For iOS, also create the app's non-secret Appfile:

```bash
cp fastlane/Appfile.example fastlane/Appfile
```

Do not copy this repository's `.github/workflows/ci.yml` or the reusable workflows into the app repository. Callers invoke the reusable workflows by tag.

Add these patterns to the app's `.gitignore` if they are not already covered:

```gitignore
*.p12
*.pfx
*.cer
*.mobileprovision
*.provisionprofile
*.jks
*.keystore
key.properties
keystore.properties
play-store-key.json
*.p8
*.pem
.env
.env.*
!.env.example
*.ipa
*.aab
*.apk
build/
DerivedData/
fastlane/vendor/
vendor/bundle/
fastlane/report.xml
fastlane/README.md
```

Optional: copy `.gitleaks.toml` from the Golden Path and set `gitleaks-config: .gitleaks.toml` in the PR caller if you need narrow allowlists for generated or vendored paths. Never allowlist production source or secret files to silence findings.

Edit the two caller workflows:

- Replace `hermannpoilpre/mobile-ci-cd-golden-path` with your Golden Path `owner/repo`.
- Set `platform: android`, `platform: ios`, or `platform: flutter` in `pr-checks.yml`.
- Set `platform: android` or `platform: ios` in `release.yml`.
- For a monorepo, set `working-directory` to the app directory in both callers.
- Keep `dry-run: true` in `release.yml` until [Step 5](#step-5-go-live-and-release-checklist).

## Step 2: Wire the app (3 minutes)

### Android signing and versioning

Create a release signing configuration in `app/build.gradle.kts` that reads only environment variables and Gradle project properties. There is intentionally no fallback to the debug signing config.

```kotlin
android {
    defaultConfig {
        // semantic-release passes -PversionName and -PversionCode to Gradle.
        versionName = (project.findProperty("versionName") as String?) ?: "0.0.0"
        versionCode = (project.findProperty("versionCode") as String?)?.toInt() ?: 1
    }

    signingConfigs {
        create("release") {
            val keystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
            if (!keystorePath.isNullOrBlank()) {
                storeFile = file(keystorePath)
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD")
                keyAlias = System.getenv("ANDROID_KEY_ALIAS")
                keyPassword = System.getenv("ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // Live CI materializes the keystore and exports the variables.
            // A local release build without them fails instead of using debug keys.
            signingConfig = signingConfigs.getByName("release")
        }
    }
}
```

Groovy DSL projects use the same `System.getenv(...)` names and `project.findProperty("versionName")`. If the app uses product flavors, apply the same version and signing logic to the variant that `bundleRelease` builds, or pass a variant-specific `ANDROID_RELEASE_TASK`.

Versioning rules:

- `versionName` is the semantic-release version, for example `1.4.0`.
- `versionCode` defaults to `major * 1_000_000 + minor * 1_000 + patch`, for example `1_004_000`. Minor and patch must be below 1000 and major below 2000.
- Set the repository variable `ANDROID_VERSION_CODE` only when the app needs a different monotonic code.

The workflow runs `./gradlew lintDebug` for lint and Fastlane lanes for tests and builds by default. Override `lint-command`, `test-command`, `build-command` in the PR caller if the project uses different Gradle variants or tasks.

Android prerequisites for a live release:

- The app already exists in Google Play Console and has been uploaded there at least once; Fastlane supply requires an existing app record.
- The service account has permission to release to the target track for that app.
- Play App Signing is enabled. Keep an offline encrypted backup of the upload keystore.

### iOS configuration

Copy `fastlane/Appfile.example` to `fastlane/Appfile`. It reads non-secret identifiers from environment variables:

- `APPLE_TEAM_ID`: Apple Developer Team ID.
- `IOS_BUNDLE_ID`: the app bundle identifier that Match and App Store Connect use.

The scheme and project are separate repository variables:

- `IOS_SCHEME`: shared Xcode scheme to test and build.
- `IOS_WORKSPACE` or `IOS_PROJECT`: set exactly one. The build fails if both or neither are set.
- `IOS_DESTINATION`: optional simulator destination for `scan`, for example `platform=iOS Simulator,name=iPhone 17`. Define it if the project has multiple simulators and the default selection is unstable.

The workflow installs CocoaPods dependencies when a `Podfile` exists. It runs `pod install` once before tests and builds. Set `ios-pod-install: false` in the caller only if the repository uses a Podfile that must not be installed, such as a vendored setup.

The default iOS lint command is `swiftformat --lint .` because SwiftFormat is preinstalled on the `macos-26` image while SwiftLint is not. If the app uses SwiftLint, a custom style, or a different directory layout, set `lint-command` in the PR caller to the project's lint command.

One-time Apple setup before a live release:

1. Create a private Git repository for Match signing assets, for example `acme/ios-signing`. Never use the app repository.
2. On a trusted Mac with Apple Developer access, initialize and populate Match for the app's bundle identifier and team using `fastlane match` with Git storage. This creates the encrypted `appstore` certificate and provisioning profile that CI will read. Keep the Match password in a password manager.
3. Create an App Store Connect Team API key under Users and Access > Integrations > App Store Connect API. Team keys are required for provisioning access. Grant the minimum role that can manage provisioning and upload TestFlight builds, and download the `.p8` file once ([Fastlane App Store Connect API](https://docs.fastlane.tools/app-store-connect-api/)).
4. For a private Match repository, create a read-only personal access token limited to that repository's contents. Encode `username:token` in base64 for `MATCH_GIT_BASIC_AUTHORIZATION`:

   ```bash
   printf '%s' 'YOUR_GITHUB_USERNAME:YOUR_READ_ONLY_TOKEN' | base64
   ```

CI never creates or revokes Apple certificates. The `beta_ios` lane calls Match with `readonly: true` into a temporary keychain ([Fastlane match](https://docs.fastlane.tools/actions/match/)). At build time it passes `DEVELOPMENT_TEAM`, manual signing, and the profile mapping to `xcodebuild` and gym's export options. By default it uses the Match profile name `match AppStore <IOS_BUNDLE_ID>`; set `IOS_PROVISIONING_PROFILE_SPECIFIER` if the Match repository uses a custom profile name. The Xcode target needs a shared scheme, but no profile file or profile UUID is committed to the app repository. App extensions and other targets that need separate profiles are outside this single-target default and require additional `export_options` mappings.

### Flutter

For Flutter-only pull-request checks:

- Set `platform: flutter` in the PR caller and `working-directory` to the Flutter package.
- Fastlane files are not required for this mode.
- Defaults are `flutter analyze`, `flutter test`, and `flutter build apk --debug`; override with `lint-command`, `test-command`, or `build-command` as needed.

Flutter release is not implemented as a first-class `platform: flutter` release input in this repository. Do not assume `platform: flutter` works in `release.yml`; the release workflow rejects it. To release a Flutter app:

- Use the native Android or iOS project with `platform: android` or `platform: ios` after validating the Gradle or Xcode project, signing configuration, and Fastlane lanes in a pilot repository, or
- Keep the Flutter PR checks and add an application-specific release job as an explicit escape hatch.

Validate the Flutter release path in a non-production repository before enabling live publishing.

## Step 3: Configure GitHub variables and secrets (3 minutes)

### Repository variables

Go to Settings > Secrets and variables > Actions > Variables. Variables are non-secret configuration and are visible in workflow logs.

| Variable | Required for | Example | Notes |
| --- | --- | --- | --- |
| `ANDROID_PROJECT_DIR` | Android, if not `.` | `.` | Gradle project directory relative to `working-directory` |
| `ANDROID_PACKAGE_NAME` | Android release | `com.acme.app` | Application ID for Play upload; do not rely on the example Appfile value |
| `ANDROID_TEST_TASK` | Optional Android PR | `testDebugUnitTest` | Gradle task for `ci_test` |
| `ANDROID_BUILD_TASK` | Optional Android PR | `assembleDebug` | Gradle task for `ci_build` |
| `ANDROID_RELEASE_TASK` | Optional Android release | `bundleRelease` | Gradle task for `beta_android` |
| `ANDROID_TRACK` | Optional Android release | `internal` | Play track |
| `ANDROID_RELEASE_STATUS` | Optional Android release | `completed` | Play release status |
| `ANDROID_VERSION_CODE` | Optional Android release | derived from SemVer | Override the derived version code |
| `APPLE_TEAM_ID` | iOS | `ABCDE12345` | Apple Developer Team ID |
| `IOS_BUNDLE_ID` | iOS | `com.acme.app` | Bundle identifier used by Appfile and Match |
| `IOS_SCHEME` | iOS | `AcmeApp` | Shared Xcode scheme |
| `IOS_WORKSPACE` | iOS | `AcmeApp.xcworkspace` | Set exactly one of workspace/project |
| `IOS_PROJECT` | iOS | `AcmeApp.xcodeproj` | Set exactly one of workspace/project |
| `IOS_DESTINATION` | Optional iOS PR | `platform=iOS Simulator,name=iPhone 17` | Passed to `scan` when set |
| `IOS_EXPORT_METHOD` | Optional iOS release | `app-store` | Fastlane gym export method |
| `IOS_PROVISIONING_PROFILE_SPECIFIER` | Optional iOS release | `match AppStore com.acme.app` | Override the Match profile name derived from `IOS_BUNDLE_ID` |
| `IOS_RELEASE_CONFIGURATION` | Optional iOS release | `Release` | Xcode build configuration |
| `IOS_OUTPUT_DIRECTORY` | Optional iOS release | `build/ios` | Relative IPA output directory; artifact upload uses this path |
| `IOS_OUTPUT_NAME` | Optional iOS release | `App.ipa` | IPA file name |
| `TESTFLIGHT_DISTRIBUTE_EXTERNAL` | Optional iOS release | `false` | Set `true` only when external distribution is intended; requires `TESTFLIGHT_GROUPS` |
| `TESTFLIGHT_SKIP_WAITING` | Optional iOS release | `false` | Set `true` for upload-only runs that skip processing and distribution |
| `TESTFLIGHT_GROUPS` | Optional iOS release | `internal-beta,qa` | Comma-separated TestFlight groups or IDs to distribute to |
| `MATCH_GIT_URL` | iOS release | `https://github.com/acme/ios-signing.git` | Match Git repository URL; the URL is not a secret |
| `MATCH_GIT_BRANCH` | Optional iOS release | `main` | Match repository branch |

### Protected environment and secrets

Create a GitHub environment named `production` under Settings > Environments. Recommended protection rules:

- Required reviewers: at least one mobile or platform maintainer.
- Deployment branches and tags: only `main`.
- Prevent self-review if your plan supports it.

Add the following secrets to the `production` environment, not to repository-level secrets. The release job declares `environment: production`, so only an approved deployment can read them.

| Secret | Platform | Value | Encoding and scope |
| --- | --- | --- | --- |
| `ASC_KEY_ID` | iOS | App Store Connect Team key ID | Key ID from the `.p8` file name |
| `ASC_ISSUER_ID` | iOS | App Store Connect issuer ID | Team key issuer UUID |
| `ASC_KEY_CONTENT` | iOS | `.p8` private key content | Raw PEM or base64; base64 is recommended |
| `MATCH_PASSWORD` | iOS | Match repository encryption password | Plain secret value |
| `MATCH_GIT_BASIC_AUTHORIZATION` | iOS, private Match repo | Base64 of `username:read_only_token` | Only read access to the Match repository |
| `ANDROID_KEYSTORE_BASE64` | Android | Base64 of the upload keystore `.jks` | Single-line base64 |
| `ANDROID_KEYSTORE_PASSWORD` | Android | Keystore password | Plain secret value |
| `ANDROID_KEY_ALIAS` | Android | Upload key alias | Plain secret value |
| `ANDROID_KEY_PASSWORD` | Android | Upload key password | Plain secret value |
| `GOOGLE_PLAY_JSON_KEY` | Android | Play service account JSON | Raw JSON or base64; base64 is recommended |
| `RELEASE_TOKEN` | Optional | Personal access token for tag/release pushes | Needed only if tag and GitHub Release events must trigger other workflows |

How to encode secrets safely:

```bash
# macOS: base64 one-line output
base64 -i AuthKey_ABC123.p8 | tr -d '\n'
base64 -i play-service-account.json | tr -d '\n'
base64 -i release-upload.jks | tr -d '\n'

# Linux
base64 -w0 AuthKey_ABC123.p8
base64 -w0 play-service-account.json
base64 -w0 release-upload.jks
```

`GOOGLE_PLAY_JSON_KEY` accepts base64-encoded JSON or raw JSON. `ASC_KEY_CONTENT` accepts base64 or raw PEM. Prefer base64 so each secret is a single line and redacts more predictably in logs. Base64 is not encryption.

`GITLEAKS_LICENSE` is different: it belongs to the PR security job, which does not use the `production` environment. Add it as an organization or repository secret if your organization requires a Gitleaks license. Public repositories and individuals typically do not need one. The PR caller maps only this secret explicitly, so other repository secrets are not inherited by pull-request jobs.

If you enable required reviewers on `production`, the release job also pauses for approval on dry-runs because it still declares the environment. For low-friction dry-runs, point the dry-run caller at a separate environment such as `production-dry-run` with no reviewers and no secrets. Never put live signing secrets in that environment.

### Token permissions

The PR caller requests `contents: read` and `pull-requests: read` (needed by Gitleaks to list pull-request commits through the GitHub API). The release caller requests `contents: write`, `pull-requests: write`, and `issues: write` so semantic-release can verify push access, create tags, and publish release notes. If repository or organization settings restrict `GITHUB_TOKEN` to read-only, the release workflow fails during semantic-release permission verification. Adjust the policy for this repository or use a fine-grained `RELEASE_TOKEN` with the required permissions.

Dry-run still needs `contents: write` because semantic-release performs a push-permission check. It does not create a tag or GitHub Release, and signing secrets are withheld.

## Step 4: Verify locally and dry-run on GitHub (2 minutes)

Local verification is optional but catches configuration errors before pushing. Install Ruby 4.1.x with Bundler 4.1.4, then install go-task, actionlint, gitleaks, trivy, and shellcheck. On macOS with Homebrew:

```bash
brew install go-task actionlint gitleaks trivy shellcheck
```

Important: some machines have Taskwarrior installed under the `task` command. The Golden Path uses go-task. Check before running:

```bash
task --list
```

You should see the Golden Path tasks. If the command complains about a missing rc file, it is Taskwarrior, not go-task. Use the go-task binary directly or adjust your PATH.

Inside the Golden Path repository (or your fork), the Taskfile mirrors CI:

```bash
task setup
task ci:dry-run
task release:dry-run
task verify
```

In the app repository, run the pinned Fastlane bundle directly instead of copying the Golden Path's self-test tasks:

```bash
BUNDLE_GEMFILE=fastlane/Gemfile BUNDLE_PATH=vendor/bundle bundle install

DRY_RUN=true BUNDLE_GEMFILE=fastlane/Gemfile BUNDLE_PATH=vendor/bundle \
  bundle exec fastlane ci_test platform:android dry_run:true
DRY_RUN=true BUNDLE_GEMFILE=fastlane/Gemfile BUNDLE_PATH=vendor/bundle \
  bundle exec fastlane ci_build platform:android dry_run:true
DRY_RUN=true BUNDLE_GEMFILE=fastlane/Gemfile BUNDLE_PATH=vendor/bundle \
  bundle exec fastlane beta_android version:1.4.0 dry_run:true
```

Replace `android` with `ios` to exercise the iOS lanes. All dry-runs need no Apple or Google credentials and perform no build, signing, or upload.

On GitHub:

1. Open a pull request. The PR caller runs the security job and the mobile verification job for the selected platform.
2. Open Actions > Release > Run workflow from `main` while `dry-run: true` is still set. Push a conventional commit first if the repository has no release-worthy commit, because semantic-release does not invoke the Fastlane prepare step when there is no version to release.
3. Confirm the log shows semantic-release computing a version and, when a release is warranted, Fastlane logging `[dry-run] beta_ios` or `[dry-run] beta_android` with no build or store activity.
4. Confirm the run has no tag, no GitHub Release, and no uploaded IPA or AAB artifact.

The release caller's `dry-run: true` is passed to semantic-release and to Fastlane through `DRY_RUN=true`. The semantic-release exec plugin runs its prepare command in dry-run when a release is warranted, which is why the Fastlane dry-run output appears in the job log.

## Step 5: Go live and release checklist

Before flipping the caller to `dry-run: false`, verify every item:

- [ ] Match repository contains the current `appstore` certificate and provisioning profile for `IOS_BUNDLE_ID`.
- [ ] App Store Connect Team API key has the needed role and its `.p8`, key ID, and issuer ID are stored in the `production` environment.
- [ ] Play Console app exists, the service account has release permission, and Play App Signing is enabled.
- [ ] Upload keystore is backed up offline and encoded correctly.
- [ ] `production` environment requires reviewer approval and restricts deployments to `main`.
- [ ] The latest `main` commit uses Conventional Commits and includes a release-worthy change since the last `v*` tag.
- [ ] The dry-run workflow is green.
- [ ] Repository rulesets allow the workflow token to create `v*` tags and GitHub Releases, or `RELEASE_TOKEN` is configured.

Then set `dry-run: false` in the app's release caller and merge to `main` (or dispatch the workflow from `main`). A live release:

1. Waits for environment approval.
2. Lets semantic-release compute the next version from Conventional Commits.
3. Runs the Fastlane release lane in `prepare`; a build or upload failure prevents tag creation.
4. Creates and pushes the `vX.Y.Z` tag and publishes the GitHub Release with generated notes.
5. Uploads the signed IPA or AAB as a workflow artifact when `upload-artifacts` is true.
6. Sends the iOS build to TestFlight or the Android bundle to the configured Play track.

Recommended rollout: keep internal TestFlight and Play internal track distribution until the signing, versioning, and release-note flow is proven. Enable external TestFlight groups only when Apple Beta App Review and rollout ownership are clear.

## Conventional commits and release behavior

semantic-release analyzes commits since the last `v*` tag using Conventional Commits:

- `fix:` produces a patch release.
- `feat:` produces a minor release.
- `feat!:` or a `BREAKING CHANGE:` footer produces a major release.
- `docs:`, `chore:`, `refactor:`, `test:`, and `ci:` do not produce a release by themselves.

Merge commits and squash-merge commit messages must preserve a Conventional Commit subject. The release config only publishes from `main`. A push without a release-worthy commit leaves the pipeline green without creating a release or running the store build.

## Troubleshooting

| Symptom | Likely cause and fix |
| --- | --- |
| `workflow not found` or `invalid workflow reference` | Caller path or tag is wrong. Replace the repository path and ensure `v1` exists on the Golden Path repository. |
| `fastlane/Appfile is required for iOS` | Copy `fastlane/Appfile.example` to `fastlane/Appfile`. |
| `IOS_WORKSPACE` / `IOS_PROJECT` error | Set exactly one repository variable and confirm the file exists at the repository working directory. |
| Gitleaks fails | Remove the secret, rotate it, and clean history. Do not add production paths to the allowlist. |
| Trivy fails | Upgrade or remove the vulnerable dependency, or document a time-bound exception outside the Golden Path. |
| Hygiene check fails with `HYG001` | A signing file or keystore is tracked. Remove it, rotate it, and add the pattern to `.gitignore`. |
| `ANDROID_PACKAGE_NAME` or Appfile example error | Set the `ANDROID_PACKAGE_NAME` repository variable or edit the package name in `fastlane/Appfile`. Never ship `com.example.mobileapp`. |
| Missing required environment variable in a live run | Secrets are missing, in repository scope instead of the `production` environment, or the environment name differs from the caller's `environment` input. |
| semantic-release reports no permission to push | Grant the release caller `contents: write`, allow write permissions in repository settings, and check tag rulesets. Dry-run performs this check too. |
| semantic-release finds no release | Commits since the last `v*` tag are not release-worthy, the workflow is not running on `main`, or the squash commit message is not conventional. |
| iOS keychain or Match failure | Verify `MATCH_PASSWORD`, `MATCH_GIT_BASIC_AUTHORIZATION`, `MATCH_GIT_URL`, branch, and that the Match profile bundle ID equals `IOS_BUNDLE_ID`. Confirm the API key is a Team key with provisioning access. |
| `GOOGLE_PLAY_JSON_KEY` parse error | Store base64-encoded JSON or raw JSON, not a file path, and check that the service account key is complete. |
| TestFlight external distribution error | Set `TESTFLIGHT_GROUPS` with `TESTFLIGHT_DISTRIBUTE_EXTERNAL=true`, and do not set `TESTFLIGHT_SKIP_WAITING=true` for external builds. |
| Play upload permission or track failure | Grant the service account app-level release permissions in Play Console and confirm `ANDROID_TRACK`. |
| Play version code already used | Increase the semantic version or set a larger `ANDROID_VERSION_CODE`. |
| iOS build cannot find scheme/workspace | Set `IOS_SCHEME` and exactly one of `IOS_WORKSPACE` / `IOS_PROJECT`; commit shared schemes in `xcshareddata/xcschemes`. |

## First-green checklist

- [ ] PR workflow runs Gitleaks, Trivy, and hygiene checks.
- [ ] Mobile job passes lint, tests, and debug/fast build.
- [ ] Release dry-run completes with no credentials, no keychain or keystore creation, and no tag or artifact.
- [ ] Production environment has required reviewers, a `main`-only branch policy, and the correct secrets.
- [ ] Live release produces a signed build, a `vX.Y.Z` tag, generated release notes, and the expected store track delivery.

For the reasoning behind the pipeline design, read [ADR 0001](adr/0001-macos-runners-strategy.md), [ADR 0002](adr/0002-code-signing-management.md), and [ADR 0003](adr/0003-reusable-workflows-over-yaml-copy.md).
