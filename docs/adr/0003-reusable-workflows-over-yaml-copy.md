# ADR 0003: Reusable workflows as a versioned Golden Path

- Status: Accepted
- Date: 2026-12-29
- Deciders: Mobile Platform / DevSecOps
- Related: [ADR 0001](0001-macos-runners-strategy.md), [ADR 0002](0002-code-signing-management.md)

## Context

A mobile organization with several iOS, Android, or Flutter repositories tends to accumulate near-identical pipelines. Each copy starts as a convenience, then drifts: one app pins an older scanner, another omits a signing guard, a third still posts signing credentials into a step, and a new Xcode or Gradle requirement requires a coordinated pull request in every repository.

Copying a starter workflow is easy on day one and expensive forever. The Golden Path needs a way to make the correct pipeline the default path, update it once, validate it centrally, and still let application teams express legitimate differences such as a monorepo working directory, a custom test task, or a self-hosted runner pool.

GitHub Actions supports reusable workflows through the `workflow_call` trigger. A caller workflow invokes another workflow at a job level, supplies typed inputs and secrets, and retains control of triggers, token permissions, concurrency, and environment selection ([GitHub Docs: reuse workflows](https://docs.github.com/en/actions/how-tos/reuse-automations/reuse-workflows)).

## Decision

### 1. Two centrally owned reusable workflows

This repository owns the mobile pipeline as two callable workflows:

- `.github/workflows/reusable-pr-checks.yml` runs Gitleaks, Trivy, mobile hygiene checks, and the platform's lint, test, and fast build verification.
- `.github/workflows/reusable-release.yml` runs semantic-release, the signed Fastlane release lane, optional artifact upload, and store publishing to TestFlight or the Google Play internal track.

Application repositories own only small caller files, copied from `templates/caller-pr.yml` and `templates/caller-release.yml`. The caller decides when a pipeline runs and what permissions it may use. The reusable workflow owns the steps, toolchain defaults, pinned actions, security gates, dry-run behavior, and Fastlane contract.

### 2. Callers control the boundary; the Golden Path controls the implementation

The caller workflow declares:

- Triggers (`pull_request`, `push` to `main`, `workflow_dispatch`).
- Top-level `permissions`.
- Concurrency behavior.
- Environment name, platform, working directory, and optional overrides.

The reusable workflow declares:

- Job graph, runner selection, steps, caching, and tool versions.
- Input validation and fail-fast messages.
- Security gates and artifact handling.
- The `Fastlane` lane invocation and semantic-release configuration contract.

A called workflow cannot elevate the caller's `GITHUB_TOKEN` permissions. The release caller must grant `contents: write`, `pull-requests: write`, and `issues: write`; the PR caller keeps `contents: read` and `pull-requests: read`. Release jobs additionally gate secrets through a GitHub environment. This separation keeps the blast radius of a PR workflow small and makes release approvals explicit in the application repository.

### 3. Version by Git tags, not by branch

Callers reference a tag in the `uses:` line:

```yaml
uses: hermannpoilpre/mobile-ci-cd-golden-path/.github/workflows/reusable-pr-checks.yml@v1
```

- `@v1` is the moving major tag for non-breaking fixes and features. It gives consumers security updates without editing callers.
- Teams that need stricter supply-chain control can pin `@v1.2.3` or a full commit SHA.
- Production callers must not reference `@main`. A pipeline should never change because someone merged to the Golden Path's default branch.
- Breaking input or behavior changes require a new major tag (`v2`). The previous major remains available for a documented migration window.
- Tags are created only after the self-validation workflow is green. Release notes describe input changes and migration steps.

### 4. Inputs are escape hatches, not a configuration language

The reusable workflows expose a deliberately small input surface:

| Workflow | Inputs | Purpose |
| --- | --- | --- |
| PR checks | `platform` (`android`, `ios`, `flutter`) | Selects toolchain and default commands |
| PR checks | `working-directory` | Supports monorepos and app subdirectories |
| PR checks | `lint-command`, `test-command`, `build-command` | Override defaults when the app has a non-standard command |
| PR checks | `run-hygiene`, `hygiene-script`, `gitleaks-config` | Configure hygiene and Gitleaks behavior |
| PR checks | `java-version`, `ruby-version`, `flutter-version`, `ios-pod-install` | Pin toolchains per app during migrations |
| PR checks and release | `ubuntu-runner`, `macos-runner` | Select hosted or self-hosted pools (see ADR 0001) |
| Release | `platform` (`ios`, `android`), `working-directory`, `environment` | Select native release lane and secret boundary |
| Release | `dry-run`, `upload-artifacts` | Control whether a live release may execute and publish artifacts |
| Release | `node-version`, `ruby-version`, `java-version`, `semantic-release-version`, `ios-pod-install` | Pin toolchains during migrations |

If an app needs a different command, pass an override first. If a class of apps needs a new capability, add a named, tested input and document it. Only fork the Golden Path when the platform or security model itself diverges, and contribute the change back rather than maintaining a permanent private copy.

### 5. Secrets are optional at the contract level and fail fast at runtime

All release signing secrets are declared `required: false`. This is deliberate: a caller can adopt the release workflow with `dry-run: true` before creating Apple or Google credentials. When a live run reaches the Fastlane lane without required variables, the lane fails immediately with a message listing the missing names. Secret names are the contract; values live only in GitHub environments.

The PR caller maps only the optional `GITLEAKS_LICENSE` secret, so repository-level signing secrets cannot reach a pull-request job by inheritance. The release caller template uses `secrets: inherit` to reduce onboarding friction and relies on the `production` environment to scope signing secrets. Regulated repositories may replace that with an explicit mapping; the reusable workflow declares every supported secret, so explicit mapping works without changing the Golden Path.

### 6. The Golden Path validates itself

`.github/workflows/ci.yml` is the repository's own quality gate:

- `actionlint` with ShellCheck validates every workflow and both caller templates.
- Gitleaks scans changed commits and pull-request history in CI, while the local task scans the working tree for leaked secrets.
- Trivy scans dependency manifests and lockfiles for HIGH and CRITICAL vulnerabilities.
- Node syntax-checks `templates/release.config.cjs`.
- Fastlane syntax, lane loading, and contract tests verify invalid input and missing credentials fail before build or store operations.
- Fixture tests verify every mobile hygiene rule fires on unsafe input and stays quiet on safe input.
- Dry-run lanes exercise both platforms and both release lanes without credentials.

Local `Taskfile.yml` mirrors these checks so a contributor can run `task verify` before opening a pull request. A change is not eligible for a version tag until self-validation passes.

### 7. Supply-chain pinning is part of the contract

- Every third-party GitHub Action is pinned to a full commit SHA with a version comment. The Golden Path validates SHAs against upstream tags when updating them.
- Fastlane is locked through `fastlane/Gemfile` and `fastlane/Gemfile.lock`.
- semantic-release and its exec plugin are version-pinned in the reusable workflow; the release configuration is versioned with each app.
- Security scanner versions are pinned in workflows: Gitleaks 8.30.1, Trivy v0.77.0, and actionlint 1.7.12. ShellCheck is supplied by the runner image or the local developer toolchain rather than downloaded by an unpinned action.

GitHub's secure-use guidance describes workflow dependency lockfiles as the strongest protection, with full-length commit SHA pinning as the baseline for repositories that have not adopted lockfiles ([GitHub secure use reference](https://docs.github.com/en/actions/reference/security/secure-use)). The Golden Path adopts SHA pinning now; a dependency lockfile can be layered on later without changing the caller contract.

### 8. Dry-run is the default adoption mode

The release caller template defaults to `dry-run: true` and the reusable workflow defaults to the same. In dry-run mode semantic-release still computes the next version and, when a release is warranted, invokes the Fastlane release lane with `DRY_RUN=true`. Fastlane logs its plan and exits before any keychain, build, signing, upload, tag, release, or artifact operation. The semantic-release step receives no signing secrets in dry-run mode. This lets a team prove versioning and plugin wiring before touching production credentials.

## Alternatives considered

### Copy a starter workflow into each app repository

A starter repository or documentation snippet copied once per app.

Rejected: it optimizes for the first hour and guarantees drift. Security scanner updates, action SHA bumps, Fastlane fixes, and new store requirements each become an N-repository migration. The Golden Path's main value is central maintenance.

### Publish composite actions instead of reusable workflows

Package each step group as a composite action and let each app compose its own job.

Rejected as the primary mechanism: composite actions are useful for step-level reuse, but the caller still owns job graphs, permissions, environment approvals, secret pass-through, and ordering. Every app would still write and drift its own YAML. Reusable workflows encapsulate the whole job boundary, including protected environments. Composite actions remain a possible internal building block if the workflows grow large.

### External pipeline orchestrator or custom CLI

Move the logic into a hosted service, a self-hosted runner controller, or an internal CLI invoked by a thin workflow.

Rejected for this repository's scope: it adds infrastructure and vendor lock-in and makes local dry-runs harder. The reusable workflows are transparent, versioned with Git, lintable, and runnable on macOS and Linux. An organization outgrowing GitHub Actions can revisit this choice, but the workflow contracts defined here remain a useful migration specification.

### Call a pinned commit SHA everywhere instead of a major tag

Every caller pins an exact commit and updates manually.

Rejected as the default: it maximizes reproducibility but recreates the N-repository update problem for security fixes. The design supports exact tags and SHAs for teams that need them, while recommending `@v1` for routine consumers.

## Consequences

### Positive

- One change updates PR checks, signing behavior, or security gates for every adopter.
- Onboarding is a short file copy plus repository configuration, not pipeline authoring.
- Tool versions, action SHAs, and security rules are audited in one place.
- Callers stay small and readable; reviewers can see the entrypoint and permission scope quickly.
- Version tags let app teams choose between automatic non-breaking updates and strict pinning.
- Local dry-runs and negative tests make changes safe to review before they reach every repository.

### Negative

- The Golden Path repository becomes an important shared dependency and blast radius.
- Input compatibility must be managed carefully; removing or renaming an input is a breaking change.
- Debugging a failed job requires understanding both the app repository and the reusable workflow revision.
- A moving major tag trades immediate reproducibility for automatic patching unless callers pin exact versions or SHAs.

### Mitigations

- Branch protection and CODEOWNERS review for `.github/workflows/`, `fastlane/`, and `scripts/`.
- Required self-validation before tagging; tags are immutable and new majors are released for breaking changes.
- Release notes call out caller-visible changes.
- Callers can pin an exact tag or SHA, and runner/command inputs provide an escape hatch without forking.
- Signing secrets remain in protected environments and are withheld from dry-runs, limiting the impact of a compromised caller change.

## References

- [GitHub Docs: reuse workflows](https://docs.github.com/en/actions/how-tos/reuse-automations/reuse-workflows)
- [GitHub Docs: reusing workflow configurations](https://docs.github.com/en/actions/reference/workflows-and-actions/reusing-workflow-configurations)
- [GitHub secure use reference](https://docs.github.com/en/actions/reference/security/secure-use)
- [Using secrets in GitHub Actions](https://docs.github.com/actions/security-guides/using-secrets-in-github-actions)
