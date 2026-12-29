# ADR 0001: macOS runners strategy

- Status: Accepted
- Date: 2026-12-29
- Deciders: Mobile Platform / DevSecOps
- Related: [ADR 0003](0003-reusable-workflows-over-yaml-copy.md)

## Context

Every iOS build, unit test run, and signed release needs macOS and Xcode. Android builds and the security gates do not: they run faster and cheaper on Linux. The Golden Path therefore needs one explicit policy for macOS capacity, not a per-repository decision made by copying YAML.

Two options are credible:

1. GitHub-hosted macOS runners (`macos-26` by default in this repository).
2. A self-hosted pool of Apple Silicon machines running ephemeral macOS VMs, typically with [Tart](https://github.com/openai/tart) and orchestrated by [Orchard](https://github.com/openai/orchard).

### What GitHub-hosted runners provide

- The standard `macos-26` label is an arm64 Apple Silicon VM with 3 cores (M1), 7 GB RAM, and 14 GB SSD for both public and private repositories. Standard runners are a fresh VM per job ([GitHub-hosted runners reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)).
- Standard runner usage is free and unlimited on public repositories. On private repositories it draws from the plan's included compute usage and is then billed per minute ([GitHub Actions billing](https://docs.github.com/billing/concepts/product-billing/github-actions)).
- GitHub manages the macOS images, Xcode installations, and runner lifecycle. The tradeoff is that teams consume GitHub's image cadence and cannot install a host-level custom kernel, use nested virtualization, or attach static IPs/private networking to standard macOS runners ([GitHub-hosted runners reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)).
- During high demand, macOS jobs may take longer to start. Hosted concurrency is also bounded by plan limits ([GitHub-hosted runners reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)).
- GitHub-hosted cache storage has a separate 10 GB included allowance per repository ([GitHub Actions billing](https://docs.github.com/billing/concepts/product-billing/github-actions)).

### Published rates relevant to the decision

Rates below are GitHub's published USD per-minute rates as of 2026-12-29 and should be re-checked before any budget decision ([Actions runner pricing](https://docs.github.com/billing/reference/actions-runner-pricing)):

| Runner | Billing SKU | Rate | Notes |
| --- | --- | --- | --- |
| Standard macOS 3- or 4-core (M1 or Intel) | `actions_macos` | $0.062/min | Free/unlimited for standard runners on public repositories; private usage draws from included compute usage first |
| macOS 5-core (M2 Pro) larger runner | `macos_xl` | $0.102/min | Larger runners require GitHub Team or Enterprise Cloud and are billed even on public repositories |
| macOS 12-core larger runner | `macos_l` | $0.077/min | Same larger-runner constraints |

For a private repository, the cash-equivalent drawdown is straightforward: 10,000 billable macOS minutes is $620 and 20,000 minutes is $1,240 per month at the standard rate. Each plan starts with a monthly included compute value: $12 on GitHub Free, $18 on Pro or Team, and $300 on Enterprise Cloud ([GitHub Actions billing](https://docs.github.com/billing/concepts/product-billing/github-actions)). Public repositories using standard runners do not consume that allowance.

### What a self-hosted Apple Silicon pool provides

- Tart runs macOS and Linux VMs on Apple Silicon using Apple's `Virtualization.Framework`, exposes near-native performance, and can distribute VM images through any OCI-compatible registry ([Tart](https://github.com/openai/tart)).
- Orchard orchestrates a cluster of bare-metal Apple Silicon machines running Tart VMs and exposes a REST API for managing them ([Orchard](https://github.com/openai/orchard)).
- Control over hardware, macOS/Xcode versions, local caches, network placement, and data residency.
- Fixed costs: machine purchase or lease, power, cooling, networking, storage, spare capacity, and the engineering time to operate the fleet. GitHub does not bill for self-hosted runner minutes, but explicitly makes the operator responsible for updating the OS and all other software ([Self-hosted runners](https://docs.github.com/en/actions/concepts/runners/self-hosted-runners)).
- Operational work that does not disappear with virtualization: golden VM image builds, Xcode upgrades, macOS security patches, runner and Orchard upgrades, certificate-free host bootstrap, VM garbage collection, capacity planning, monitoring, and cache invalidation. On macOS 15 and later, Orchard's own documentation calls out the Local Network privacy permission and a privileged helper workaround for workers ([Orchard](https://github.com/openai/orchard)).
- A self-hosted runner does not guarantee a clean instance per job ([Self-hosted runners](https://docs.github.com/en/actions/concepts/runners/self-hosted-runners)). Ephemeral isolation is an engineering property you must build and test: one Tart VM per job, destroyed after the job, never executing a job on the bare host.

### Trade-off summary

| Dimension | GitHub-hosted standard macOS | Self-hosted Apple Silicon + Tart/Orchard |
| --- | --- | --- |
| Fixed cost | None | Hardware/lease, power, network, staff, spare capacity |
| Variable cost | $0.062/min private; free standard usage on public repos | Near-zero marginal cost once hardware is paid for |
| Cost efficiency | Best at low and bursty volume; public repos are hard to beat | Better at sustained, high utilization across many apps |
| Xcode/SDK agility | Follows GitHub image releases | You control image builds and can adopt betas early |
| Queue time | Shared capacity; can spike during demand | Bounded by your fleet; queues when all VMs are busy |
| Isolation | Fresh VM per job | Only as strong as the Tart VM lifecycle; host compromise persists across jobs |
| Caching | Managed `actions/cache`, 10 GB included per repo | Local registries/caches with custom eviction and isolation |
| Maintenance | Low: GitHub patches images | High: OS, Xcode, runner, orchestrator, storage, monitoring |
| Network/compliance | GitHub-hosted egress and features | VPC, private caches, data residency, custom controls |
| Failure domain | GitHub incident or image regression | Your fleet, orchestration control plane, and on-call rotation |

## Decision

1. Default all iOS jobs to GitHub-hosted `macos-26`. Keep Android and security jobs on GitHub-hosted `ubuntu-24.04`.
2. Treat the macOS and Linux runner labels as inputs (`macos-runner`, `ubuntu-runner`) on both reusable workflows. Switching to a self-hosted pool is a caller configuration change, not a fork of the Golden Path.
3. Consider a self-hosted Tart/Orchard pool only when at least one of these conditions is sustained:
   - macOS consumption exceeds roughly 15,000 billable minutes per month for three consecutive months, or the team carries a sustained queue-time problem that hosted capacity or larger runners cannot fix.
   - The team must validate or ship with a specific Xcode beta or exact Xcode build earlier than GitHub's hosted images allow.
   - Data residency, private networking, or internal cache access cannot be satisfied by GitHub-hosted runners.
   - The organization needs dedicated macOS concurrency beyond hosted plan and larger-runner limits.
4. A public repository using free standard hosted runners has no cost case for self-hosting. Only an Xcode-timing, isolation, or networking requirement justifies it there.
5. If a self-hosted pool is approved:
   - Run one ephemeral Tart VM per job and destroy it afterwards. Do not run jobs directly on the bare host.
   - Build and patch golden VM images on a schedule, version them in an OCI registry, and roll back by image tag.
   - Reserve the self-hosted label (for example `golden-path-macos`) for trusted branches or private repositories. Do not expose it to untrusted fork pull requests.
   - Isolate caches per trust boundary and erase workspaces between jobs.
   - Keep GitHub-hosted runners as the fallback label during fleet incidents.
   - Define an on-call owner, patch SLA, capacity alarm, and quarterly cost review.
6. Revisit this ADR if Xcode release timing, macOS pricing, or the size of the mobile portfolio changes materially.

Example caller override for a self-hosted pool:

```yaml
with:
  platform: ios
  macos-runner: golden-path-macos
```

The runner label must identify a pool the caller is authorized to use. Use a dedicated label per runner group so a single string label cannot accidentally select an unintended machine.

## Consequences

### Positive

- No fixed infrastructure or macOS maintenance burden for the default path.
- Public repositories get standard macOS capacity at no per-minute cost.
- Ephemeral hosted VMs give strong job isolation without bespoke VM lifecycle code.
- Teams can migrate to dedicated Apple Silicon when economics or control requirements justify it, without changing application pipelines.

### Negative

- Private-repository macOS minutes are the largest variable CI cost.
- Hosted Xcode availability follows GitHub's image publication schedule.
- Hosted cache capacity and networking features are limited.
- A self-hosted pool adds a significant operational and security surface, including image pipelines, host patching, and orchestration control-plane access.

### Risks and mitigations

- Cost creep: review macOS minutes monthly, cancel superseded runs, and run PR builds that do not require macOS on Linux.
- Queue spikes: keep a hosted fallback, prioritize release jobs, and cache dependencies.
- Self-hosted compromise: use ephemeral VMs, restrict runners to trusted workflows, pin actions to commit SHAs, rotate credentials, and never place long-lived signing keys on a persistent host.

## References

- [GitHub-hosted runners reference](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)
- [GitHub Actions billing](https://docs.github.com/billing/concepts/product-billing/github-actions)
- [Actions runner pricing](https://docs.github.com/billing/reference/actions-runner-pricing)
- [Self-hosted runners](https://docs.github.com/en/actions/concepts/runners/self-hosted-runners)
- [Tart](https://github.com/openai/tart)
- [Orchard](https://github.com/openai/orchard)
