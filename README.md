# mobile-ci-cd-golden-path

A versioned, reusable CI/CD Golden Path for mobile apps: pull-request security gates, Fastlane-based signed releases, semantic versioning, protected store uploads, and local verification that works without Apple or Google credentials.

Built for teams that are tired of copy-pasted mobile pipelines, static signing keychains, and releases that only one engineer knows how to run.

## The 30-second version

- Reusable GitHub Actions workflows cover PR checks and releases for Android, iOS, and Flutter PR validation. App repositories keep only a small caller file.
- Fastlane handles tests, debug builds, and signed TestFlight and Google Play internal-track releases with environment-driven credentials and a real `dry_run` mode.
- Shift-left security is built in: Gitleaks secret scanning, Trivy dependency scanning, and mobile hygiene rules for signing material, cleartext traffic, debug flags, and WebView debugging.
- Everything is verifiable locally with `task verify`: workflow linting, Fastlane syntax and contract tests, hygiene fixtures, scans, and credential-free dry-runs.
- No certificates, provisioning profiles, keystores, API keys, or store credentials live in the repository.

## CI/CD flow

```mermaid
flowchart LR
  subgraph LOCAL["Local parity"]
    direction TB
    TASK["task verify"] --> LINT["actionlint + ShellCheck"]
    TASK --> TESTS["Fastlane contract + hygiene fixtures"]
    TASK --> SCANS["Gitleaks + Trivy"]
    TASK --> DRY["Fastlane ci + release dry-runs"]
  end

  subgraph PRS["Pull request"]
    direction TB
    PRC["caller-pr.yml"] --> PRW["reusable-pr-checks.yml"]
    PRW --> SEC["Security job<br/>Gitleaks · Trivy · hygiene"]
    PRW --> MOB["Mobile job<br/>Android · iOS · Flutter"]
    SEC --> PRG["Required checks green"]
    MOB --> PRG
  end

  subgraph RELS["Release: push to main or manual dispatch"]
    direction TB
    RELC["caller-release.yml"] --> ENV["Protected environment<br/>approval + scoped secrets"]
    ENV --> RELW["reusable-release.yml"]
    RELW --> SEM["semantic-release<br/>next version + release notes"]
    SEM -->|"no release-worthy commits"| NOOP["No release"]
    SEM -->|"release warranted"| MODE{"dry-run?"}
    MODE -->|"true"| PLAN["Fastlane dry-run<br/>no signing · build · upload"]
    MODE -->|"false"| LIVE["Fastlane beta lane<br/>ephemeral keychain / keystore"]
    LIVE --> STORE["TestFlight internal<br/>or Play internal track"]
    LIVE --> TAG["Tag vX.Y.Z + GitHub Release + artifact"]
  end
```

## Quickstart

Requirements: Ruby 4.1.x with Bundler 4.1.4, go-task, actionlint, Gitleaks, Trivy, and ShellCheck. On macOS:

```bash
brew install go-task actionlint gitleaks trivy shellcheck
```

Important: the binary from go-task is usually named `task`, which can collide with Taskwarrior. Run `task --list`; if it complains about a missing rc file, it is Taskwarrior, so put go-task's `task` first on your `PATH`.

```bash
# Install Fastlane at the pinned version into the local bundle path.
task setup

# Lint workflows and scripts, check Fastlane, run security scans, and dry-run every lane.
task verify

# Show the release dry-run output with a sample semantic version.
task release:dry-run
```

`task verify` requires no Apple or Google credentials. Trivy downloads its vulnerability database on first use.

### Local task reference

| Command | What it verifies | Credentials |
| --- | --- | --- |
| `task setup` | Installs Fastlane from `fastlane/Gemfile.lock` | None |
| `task verify` | Runs every task below in order | None |
| `task lint:workflows` | `actionlint` on workflows and caller templates | None |
| `task lint:shell` | ShellCheck on `scripts/*.sh` | None |
| `task check:fastlane` | Ruby syntax and Fastlane lane loading | None |
| `task test:fastlane` | Invalid platform/SemVer, unsafe TestFlight options, and missing live credentials fail fast | None |
| `task check:hygiene` | Safe and unsafe fixtures for all hygiene rules | None |
| `task scan:secrets` | Gitleaks working-tree scan | None |
| `task scan:deps` | Trivy filesystem scan for HIGH and CRITICAL vulnerabilities | None |
| `task ci:dry-run` | `ci_test` and `ci_build` on iOS and Android | None |
| `task release:dry-run` | `beta_ios` and `beta_android` at version `1.4.0` | None |

## What is included

| Layer | What it provides | Where |
| --- | --- | --- |
| PR checks | Gitleaks, Trivy, hygiene checks, lint, tests, fast build, dependency caching | [reusable-pr-checks.yml](.github/workflows/reusable-pr-checks.yml) |
| Release | semantic-release versioning and notes, signed Fastlane build, TestFlight or Play upload, dry-run, artifacts | [reusable-release.yml](.github/workflows/reusable-release.yml) |
| Fastlane | Clean iOS and Android lanes with environment-only credentials and explicit dry-run exits | [fastlane/Fastfile](fastlane/Fastfile), [Appfile.example](fastlane/Appfile.example) |
| Security | Secret scanning config, dependency scan, and hygiene rules HYG001-HYG008 | [.gitleaks.toml](.gitleaks.toml), [check-mobile-hygiene.sh](scripts/check-mobile-hygiene.sh) |
| Local parity | Taskfile orchestrating lint, scans, fixture tests, contract tests, and dry-runs | [Taskfile.yml](Taskfile.yml) |
| Adoption | Copy-ready caller workflows and semantic-release config | [templates/](templates/) |
| Self-CI | Validates this repository with actionlint, Gitleaks, Trivy, Fastlane tests, and dry-runs | [ci.yml](.github/workflows/ci.yml) |
| Release notes | v1 scope, adoption summary, verification, and known limits | [v1.md](docs/release-notes/v1.md) |

### Fastlane lanes

| Lane | Purpose | Live behavior | Dry-run behavior |
| --- | --- | --- | --- |
| `ci_test` | Unit tests | iOS `scan` or Android `testDebugUnitTest` | Logs planned test command and exits |
| `ci_build` | Fast debug verification | Unsigned iOS simulator build or Android `assembleDebug` | Logs planned build and exits |
| `beta_ios` | TestFlight beta | Ephemeral keychain, Match read-only, signed IPA, TestFlight upload and internal distribution | Logs plan and exits before any signing |
| `beta_android` | Play internal track beta | Signed AAB from env keystore, version properties, Play upload | Logs plan and exits before any signing |

Every lane accepts `dry_run:true` or `DRY_RUN=true`. Live lanes validate SemVer and required configuration before touching signing or store tools.

### Mobile hygiene rules

`scripts/check-mobile-hygiene.sh` is a fast guardrail, not a full SAST product. It reports GitHub annotations for:

| Rule | Checks for |
| --- | --- |
| `HYG001` | Signing or store credential files present in the tree (`.p12`, `.p8`, `.pem`, `.mobileprovision`, `.jks`, `key.properties`, Play JSON, and similar) |
| `HYG002` | Private key blocks in text files |
| `HYG003` | Android `usesCleartextTraffic="true"` or `android:debuggable="true"` |
| `HYG004` | iOS App Transport Security `NSAllowsArbitraryLoads` |
| `HYG005` | Plaintext HTTP endpoints in app source and configuration, excluding loopback and XML namespaces |
| `HYG006` | Hardcoded signing passwords or keystore file paths |
| `HYG007` | Android release signing wired to the debug signing config |
| `HYG008` | WebView remote debugging left enabled |

## Security and dry-run semantics

- Signing material never lives in Git. `.gitignore`, Gitleaks, and HYG001/HYG002 enforce that boundary.
- PR jobs request only `contents: read` and `pull-requests: read` and never receive signing secrets.
- Release jobs run in a protected GitHub environment. Signing secrets are injected only into live runs.
- iOS creates a random temporary keychain per job and deletes it in an `ensure` block. Match runs with `readonly: true`.
- Android decodes the keystore into `$RUNNER_TEMP` with mode `600` and removes it in an `always()` step.
- Apple, Google, and Match secret values accept base64 encodings where applicable so they remain single-line secrets; base64 is encoding, not encryption.
- All third-party GitHub Actions are pinned to full commit SHAs.

### What dry-run means

A release dry-run is intentionally credential-free:

- semantic-release still validates repository push permission, so the caller needs `contents: write` even for dry-run.
- semantic-release computes the next version and release notes. If the commit history warrants a release, the exec plugin invokes the Fastlane release lane with `DRY_RUN=true`; Fastlane logs the planned actions and exits.
- Signing secrets are replaced with empty strings in the semantic-release step. No keychain or keystore is created, nothing is built or signed, no store API is called, and no tag, GitHub Release, or artifact is produced.
- If no commit since the last `v*` tag warrants a release, semantic-release exits without invoking Fastlane.

## Supported platforms

| Platform | PR checks | Release pipeline | Notes |
| --- | --- | --- | --- |
| Android | Yes | Yes | JDK 21, Gradle, signed AAB to Play internal track |
| iOS | Yes | Yes | `macos-26`, CocoaPods optional, Match read-only, TestFlight internal by default |
| Flutter | Yes | Not first-class | PR checks run `flutter analyze`, `flutter test`, `flutter build apk --debug`; native release lanes do not run `flutter build` |

Flutter release is deliberately called out as a limitation rather than claimed as supported. See [docs/onboarding.md](docs/onboarding.md#flutter) for the options.

## Adoption

Read [docs/onboarding.md](docs/onboarding.md) for the 10-minute adoption path: copy the files, configure repository variables and the protected `production` environment, run a credential-free dry-run, and then enable live releases.

The short version:

1. Copy `fastlane/Fastfile`, `Gemfile`, `Gemfile.lock`, `Appfile.example`, `scripts/check-mobile-hygiene.sh`, `templates/release.config.cjs`, and the two caller templates into the app repository.
2. Replace `hermannpoilpre/mobile-ci-cd-golden-path` in the caller templates and ensure the `v1` tag exists.
3. Wire Android signing/versioning or the iOS Appfile and Match repository.
4. Add repository variables and `production` environment secrets.
5. Run the pull-request checks and release dry-run before setting `dry-run: false`.

## Repository map

```text
mobile-ci-cd-golden-path/
├── README.md
├── LICENSE
├── Taskfile.yml
├── docs/
│   ├── onboarding.md
│   ├── adr/
│   │   ├── 0001-macos-runners-strategy.md
│   │   ├── 0002-code-signing-management.md
│   │   └── 0003-reusable-workflows-over-yaml-copy.md
│   └── release-notes/
│       └── v1.md
├── fastlane/
│   ├── Fastfile
│   ├── Appfile.example
│   ├── Gemfile
│   └── Gemfile.lock
├── scripts/
│   ├── check-mobile-hygiene.sh
│   ├── test-fastlane-contract.sh
│   └── test-hygiene-fixtures.sh
├── templates/
│   ├── caller-pr.yml
│   ├── caller-release.yml
│   └── release.config.cjs
├── tests/fixtures/hygiene/
│   ├── safe/
│   └── unsafe/
├── .github/workflows/
│   ├── ci.yml
│   ├── reusable-pr-checks.yml
│   └── reusable-release.yml
├── .gitleaks.toml
└── .gitignore
```

## Architecture decisions

| ADR | Decision | Read it for |
| --- | --- | --- |
| [0001: macOS runners strategy](docs/adr/0001-macos-runners-strategy.md) | Default to GitHub-hosted `macos-26`; use self-hosted Tart/Orchard only when sustained cost, Xcode timing, networking, or concurrency conditions justify it | Cost model, queue and caching tradeoffs, isolation, maintenance |
| [0002: Code-signing management](docs/adr/0002-code-signing-management.md) | Ephemeral signing per job, Match read-only, environment-scoped secrets, scoped store API keys, documented rotation | Keychain/keystore lifecycle, secret inventory, alternatives and incident handling |
| [0003: Reusable workflows over YAML copy](docs/adr/0003-reusable-workflows-over-yaml-copy.md) | Versioned reusable workflows as a Golden Path with caller-owned permissions and explicit escape hatches | Versioning, caller contract, permissions, supply-chain pinning, migration |

## Toolchain and supply chain

Default tool versions (overridable through workflow inputs where noted):

- Runners: `ubuntu-24.04`, `macos-26`
- Java 21, Ruby 4.1.0, Node.js 26.15.1, Flutter 3.50.4
- Fastlane 2.243.0, semantic-release 26.0.3 with `@semantic-release/exec` 8.0.1
- Gitleaks 8.30.1, Trivy 0.77.0, actionlint 1.7.12

<details>
<summary>Pinned GitHub Actions</summary>

| Action | Version | Commit SHA |
| --- | --- | --- |
| `actions/checkout` | v7.0.1 | `3d3c42e5aac5ba805825da76410c181273ba90b1` |
| `actions/setup-java` | v6.3.0 | `d1374f8ac74474200d16ef8ecee22c7ae7a51880` |
| `actions/cache` | v6.1.0 | `55cc8345863c7cc4c66a329aec7e433d2d1c52a9` |
| `actions/upload-artifact` | v7.0.2 | `cf430e030ddbb5b0abf93d22962f4752f3646cd9` |
| `actions/setup-node` | v7.2.0 | `8fccf151e3ba8038c300f83b40c8fd1e94f9c5ce` |
| `ruby/setup-ruby` | v1.353.0 | `34b365e1e32b15356c6b9ac5c747c8bcfc9ffd5b` |
| `gradle/actions/setup-gradle` | v6.5.0 | `e8fca55a592a1b6a1217db26eec54c8faaf5aceb` |
| `subosito/flutter-action` | v2.24.0 | `65e5822761c45b7f5db6a348c78e39e77e3ff2dc` |
| `gitleaks/gitleaks-action` | v3.0.0 | `e0c47f4f8be36e29cdc102c57e68cb5cbf0e8d1e` |
| `aquasecurity/trivy-action` | v0.36.0 | `ed142fd0673e97e23eac54620cfb913e5ce36c25` |
| `raven-actions/actionlint` | v2.3.0 | `b2c081142d48083ced1b35912160cab58b91b816` |
| `cycjimmy/semantic-release-action` | v8.1.4 | `ad51787758d9654d5a75150a89a6fa9b3ccef95e` |

</details>

## Verification scope

This repository verifies workflow syntax, shell scripts, Fastlane syntax and failure contracts, hygiene fixtures, dependency scans, and credential-free dry-runs locally and in its self-CI workflow. Live Apple signing, TestFlight upload, Android store signing, and Google Play upload require adopter store accounts and credentials; they are intentionally not exercised by this repository's CI.

## License

MIT. See [LICENSE](LICENSE).
