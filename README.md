# Hummingbird Mirror

[![Mirror](https://github.com/curantes/hummingbird-mirror/actions/workflows/mirror.yml/badge.svg?branch=main)](https://github.com/curantes/hummingbird-mirror/actions/workflows/mirror.yml?query=branch%3Amain)
[![Policy](https://github.com/curantes/hummingbird-mirror/actions/workflows/policy.yml/badge.svg?branch=main)](https://github.com/curantes/hummingbird-mirror/actions/workflows/policy.yml?query=branch%3Amain)
[![Lint](https://github.com/curantes/hummingbird-mirror/actions/workflows/lint.yml/badge.svg?branch=main)](https://github.com/curantes/hummingbird-mirror/actions/workflows/lint.yml?query=branch%3Amain)
[![Mirror alerts](https://img.shields.io/github/issues/curantes/hummingbird-mirror/mirror-alert?label=mirror%20alerts)](https://github.com/curantes/hummingbird-mirror/issues?q=is%3Aissue+is%3Aopen+label%3Amirror-alert)
[![Mirrored tags](https://img.shields.io/badge/dynamic/yaml?url=https%3A%2F%2Fraw.githubusercontent.com%2Fcurantes%2Fhummingbird-mirror%2Fmain%2Fmirror%2Fimages.yaml&query=%24.images.length&label=mirrored%20tags&color=blue)](mirror/images.yaml)
[![Renovate](https://img.shields.io/badge/renovate-enabled-brightgreen?logo=renovatebot)](https://github.com/curantes/hummingbird-mirror/issues/11)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

An independent mirror of [Red Hat® Hardened Images](https://gitlab.com/redhat/hummingbird/containers) (Project Hummingbird, `registry.access.redhat.com/hi/*`). **This project has no affiliation with Red Hat, LLC and is not endorsed or supported by Red Hat.** The checks described below are our own.

Images are **not rebuilt**. This pipeline verifies, tests and scans each approved upstream digest, then copies it to the mirror unchanged: same digest, with the Red Hat signatures and attestations. We then attach our own signed approval, a SLSA verification summary attestation (VSA). The VSA records that our checks passed; it is not a statement by Red Hat.

## At a Glance

What you get from the mirror:

- **Unchanged images.** The mirrored digest is identical to the upstream digest. Nothing is rebuilt or repackaged.
- **Verified origin.** The Red Hat signature and SBOM attestation are verified before the copy and again on the mirror, and they are copied along with the image.
- **Tested on both architectures.** Sanity tests and a Grype scan run natively on amd64 and arm64.
- **A vulnerability gate.** A new stream must have no fixable HIGH or CRITICAL findings, and a refresh must not add any. See [Vulnerability Gate](#vulnerability-gate) and [Known Limitations](#known-limitations).
- **No silent rollbacks.** A refresh to an older build or a lower version than the mirrored one fails. See [Rollback Guard](#rollback-guard).
- **A signed approval.** Every promoted digest carries our VSA, signed without a long-lived key through the identity of the promotion workflow. Tags move only after it exists. All approvals are listed under [Attestations](https://github.com/curantes/hummingbird-mirror/attestations).
- **Enforcement at admission.** A Kyverno policy, tested in a cluster, admits only images that have both. See [Verifying Images](#verifying-images).

How the pipeline itself is protected:

- Actions are pinned by commit SHA and tools by version. Renovate updates them after a 3-day minimum release age, and those updates are not merged automatically.
- Workflows start without token permissions, and each job gets only what it needs. actionlint, ShellCheck and zizmor check every PR.
- `main` changes only through PRs with required checks.
- Every approved digest is re-verified and rescanned weekly. A failure opens a [`mirror-alert`](https://github.com/curantes/hummingbird-mirror/issues?q=is%3Aissue+label%3Amirror-alert) issue.
- Security problems can be reported privately; see [SECURITY.md](SECURITY.md).

## Available Images

All images are multi-arch (`linux/amd64`, `linux/arm64`) under `ghcr.io/curantes/hummingbird-mirror/`. They are grouped by the categories of the Red Hat [Hummingbird catalog](https://images.redhat.com/) and sorted alphabetically within each group.

```bash
docker pull ghcr.io/curantes/hummingbird-mirror/go:1.27
```

The tables list one tag per mirrored stream: the tag that moves with that stream. Each image also has version and timestamp tags, described under [Tagging Convention](#tagging-convention). Each image name links to its package page, which lists every tag and digest on the mirror. All packages are listed [here](https://github.com/curantes?tab=packages&repo_name=hummingbird-mirror).

### Operating System

| Image | Stream tags | Contents | User |
|---|---|---|---|
| [`core-runtime`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fcore-runtime) | `latest` | glibc runtime with bash | 65532 |
| [`static`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fstatic) | `latest` | CA certificates, tzdata; no shell, no libc | 65532 |

### Programming Languages & Runtimes

| Image | Stream tags | Contents | User |
|---|---|---|---|
| [`go`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fgo) | `1.26`, `1.27` | Go toolchain, gcc, git, make | root |
| [`go`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fgo) | `1.26-builder`, `1.27-builder` | the above plus dnf | root |
| [`nodejs`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fnodejs) | `22`, `24`, `26` | Node.js with npm and npx; ships bash (`docker-entrypoint.sh`) | 65532 |
| [`nodejs`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fnodejs) | `22-builder`, `24-builder`, `26-builder` | the above plus dnf | 65532 |
| [`openjdk`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fopenjdk) | `21`, `25` | JDK (javac, jshell) | 65532 |
| [`openjdk`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fopenjdk) | `21-runtime`, `25-runtime` | headless JRE; distroless, no shell | 65532 |
| [`openjdk`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fopenjdk) | `21-builder`, `25-builder` | JDK plus bash and dnf | 65532 |
| [`php`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fphp) | `8.5` | PHP CLI with common extensions; ships bash | root |
| [`php`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fphp) | `8.5-builder` | the above plus Composer and dnf | root |
| [`php`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fphp) | `8.5-fpm` | PHP-FPM on port 9000; distroless, no shell or CLI | 65532 |
| [`php`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fphp) | `8.5-fpm-builder` | PHP-FPM plus PHP CLI, Composer, bash and dnf | 65532 |
| [`python`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fpython) | `3.11`–`3.15` | CPython with pip and venv; distroless, no shell | 65532 |
| [`python`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fpython) | `3.11-builder`–`3.15-builder` | the above plus bash and dnf | 65532 |
| [`rust`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Frust) | `1` | Rust toolchain (cargo, clippy, rustfmt), gcc, git, make | root |
| [`rust`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Frust) | `1-builder` | the above plus dnf | root |

### Database & Data Management

| Image | Stream tags | Contents | User |
|---|---|---|---|
| [`etcd`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fetcd) | `3` | etcd, etcdctl and etcdutl; client port 2379, peer port 2380, data in `/var/lib/etcd`; distroless, no shell | 65532 |
| [`etcd`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fetcd) | `3-builder` | the above plus bash, curl and dnf | 65532 |
| [`valkey`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fvalkey) | `7.2`, `8.0`, `8.1`, `9.0`, `9.1`, `9.2` | Valkey server and CLI on port 6379, data in `/data`; runs without a configuration, so protected mode refuses remote clients until you set a password (`--requirepass`) or mount one; ships bash | 65532 |
| [`valkey`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fvalkey) | `7.2-builder`, `8.0-builder`, `8.1-builder`, `9.0-builder`, `9.1-builder`, `9.2-builder` | the above plus curl and dnf | 65532 |

### Developer Tools

| Image | Stream tags | Contents | User |
|---|---|---|---|
| [`curl`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fcurl) | `8` | curl with HTTP/2 and OpenSSL, and the system CA trust store; the entrypoint is `curl`; distroless, no shell | 65532 |
| [`curl`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fcurl) | `8-builder` | the above plus bash and dnf | 65532 |
| [`git`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fgit) | `2` | git with HTTP(S) and SSH remotes; the entrypoint is `git`, working directory `/git`; ships bash, less and the ssh client; the image has no passwd entry for 65532, so for SSH remotes mount an `/etc/passwd` with one (Podman adds it automatically, Docker and Kubernetes don't) | 65532 |
| [`git`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fgit) | `2-builder` | the above plus curl and dnf | 65532 |

### Messaging

| Image | Stream tags | Contents | User |
|---|---|---|---|
| [`rabbitmq`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Frabbitmq) | `4.3`, `4.4` | RabbitMQ broker and CLI tools; AMQP on 5672, data in `/var/lib/rabbitmq` (keep the hostname stable, it names the node and its data directory); `guest` only works from inside the container; plugins such as `rabbitmq_management` ship but are disabled, and `/etc/rabbitmq` isn't writable, so mount an `enabled_plugins` file to enable them; ships bash | 65532 |
| [`rabbitmq`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Frabbitmq) | `4.3-builder`, `4.4-builder` | the above plus curl and dnf | 65532 |

### Networking

| Image | Stream tags | Contents | User |
|---|---|---|---|
| [`coredns`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fcoredns) | `1.15` | CoreDNS; without a Corefile, answers `whoami` on port 53; pass `-conf` to use a mounted Corefile; the binary has no file capabilities, so port 53 needs unprivileged low ports (Docker's default; with Podman add `--sysctl net.ipv4.ip_unprivileged_port_start=0`); distroless, no shell | 65532 |
| [`coredns`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fcoredns) | `1.15-builder` | the above plus bash, curl and dnf | 65532 |

### Web Services

| Image | Stream tags | Contents | User |
|---|---|---|---|
| [`haproxy`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fhaproxy) | `3.0` | HAProxy (LTS); ships no configuration, mount one at `/usr/local/etc/haproxy/haproxy.cfg`; distroless, no shell | `haproxy` (999) |
| [`haproxy`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fhaproxy) | `3.0-builder` | the above plus bash, curl and dnf | `haproxy` (999) |
| [`nginx`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fnginx) | `1` | nginx serving a default page on port 8080; configuration in `/etc/nginx/conf.d/`; distroless, no shell | 65532 |
| [`nginx`](https://github.com/curantes/hummingbird-mirror/pkgs/container/hummingbird-mirror%2Fnginx) | `1-builder` | the above plus bash, curl and dnf | 65532 |

The approved set is defined in [`mirror/images.yaml`](mirror/images.yaml).

## Usage

### Tagging Convention

- `<stream>[-variant]` (e.g. `1.26`, `21-runtime`, `1-builder`, `latest`): moves to each newly approved digest. The streams are the ones of the Red Hat catalog, so how much a tag moves depends on the image: `go:1.27` stays on Go 1.27.x, while `rust:1` moves from Rust 1.99 to 1.100, because the catalog has one stream per Go minor version and a single Rust stream.
- `<version>[-variant]` (e.g. `1.26.10`, `21.0.12-runtime`): the upstream version. It can move when Red Hat rebuilds the same version.
- `<version or stream>[-variant]-<UTC timestamp>` (e.g. `1.26.10-20261024T213500Z`): unique per approval and never overwritten.

**Pin by digest** (`image@sha256:…`) in production. The mirrored digest is identical to the upstream digest, so the Red Hat catalog, CVE and VEX data apply to it directly.

### Typical Multi-Stage Builds

```dockerfile
# Go: build with the toolchain, run on static
FROM ghcr.io/curantes/hummingbird-mirror/go:1.27 AS build
WORKDIR /src
COPY . .
RUN CGO_ENABLED=0 go build -o /out/app .

FROM ghcr.io/curantes/hummingbird-mirror/static:latest
COPY --from=build /out/app /app
ENTRYPOINT ["/app"]
```

```dockerfile
# Java: build with the JDK, run on the distroless JRE
FROM ghcr.io/curantes/hummingbird-mirror/openjdk:25-builder AS build
# ... build your jar with Maven/Gradle ...

FROM ghcr.io/curantes/hummingbird-mirror/openjdk:25-runtime
COPY --from=build /build/target/app.jar /app/app.jar
ENTRYPOINT ["java", "-jar", "/app/app.jar"]
```

## Pipeline

[`mirror.yml`](.github/workflows/mirror.yml) reads the allowlist and runs [`verify-promote.yml`](.github/workflows/verify-promote.yml) for every entry:

1. **Verify upstream:** the source must be pinned by digest to a multi-arch index (amd64 and arm64). The Red Hat signature and SPDX SBOM attestation must verify against an upstream key in [`policy/keys/`](policy/keys), today Red Hat release key 3 ([`redhat-release3.pub`](policy/keys/redhat-release3.pub)). The upstream version must belong to the tag's stream (`go:1.26` must contain 1.26.x).
2. **Test and scan** natively on amd64 and arm64:
   - sanity tests from `tests/<name>/test.sh`
   - a Syft SBOM, with a check that Hummingbird OS and its RPMs are detected
   - on a refresh, the rollback guard described below
   - a Grype scan and the vulnerability gate described below
3. **Promote** (on `main` only: manual runs, and pushes and scheduled runs for entries whose stream tag doesn't point at the pinned digest yet):
   1. Copy the image by digest, plus what upstream signed with one of its keys: the attestations of the index and its platform images ([`copy-attestations.sh`](.github/scripts/copy-attestations.sh)) and the signatures in the cosign `.sig` tag ([`copy-signature.sh`](.github/scripts/copy-signature.sh)). Everything else attached to the image is left behind with a warning. The one exception is the time and position in a signature's log entry, which only Red Hat's own log could confirm. The upstream `.att` and `.sbom` tags are not copied, because nothing here verifies them.
   2. Re-verify the copy against the Red Hat release key.
   3. Attest a VSA (`https://slsa.dev/verification_summary/v1`).
   4. Only then move the tags.

A digest that fails is never promoted: the tags stay on the last approved digest. Scheduled weekly runs re-verify and rescan every entry, and promote the ones that pass and aren't on the mirror yet.

PRs and pushes to `main` check entries whose source or `tests/<name>/` changed; changes to the pipeline (the workflows, `.github/scripts/` or `policy/keys/`) check every entry. Pushes also retry every entry whose stream tag on the mirror doesn't point at its pinned digest yet, so a failed or cancelled promotion is picked up by the next push or the next weekly run. A manual run checks and promotes every entry.

Registry reads, tool downloads and the attestation are retried, so a dropped connection doesn't fail a run ([`retry.sh`](.github/scripts/retry.sh)). A check that keeps failing still fails the entry.

### Vulnerability Gate

The gate counts **fixable HIGH and CRITICAL** findings: Grype matches of that severity for which a fixed package version exists. What it requires depends on the baseline, the digest the mirror stream tag (e.g. `go:1.27`) points at when the run starts. That is the image you keep getting if the pinned digest is rejected.

| Mode | When | Requirement |
|---|---|---|
| `new-stream` | the stream tag doesn't exist yet | no fixable HIGH/CRITICAL findings |
| `refresh` | the stream tag points at another digest | no fixable HIGH/CRITICAL finding that the baseline doesn't have |
| `audit` | the stream tag already points at the pinned digest | none; findings are reported in the run summary |

A refresh is compared with the baseline because upstream rebuilds often still carry a few fixable findings. Rejecting such a rebuild would leave the mirror on the older digest, which has more. Both images are scanned in the same job with the same Grype database, and a finding is identified by vulnerability ID, package name and package type, so a package update that still carries the same CVE isn't counted as new. The logic lives in [`.github/scripts/vuln-gate.sh`](.github/scripts/vuln-gate.sh) and has fixture tests.

The weekly run reports the findings of approved digests without failing on them. It still fails, and opens a `mirror-alert` issue, when a signature, a test or package detection fails.

### Rollback Guard

Upstream tags can move back to an older build or version, and Renovate proposes whatever they point at. A refresh therefore fails when its `org.opencontainers.image.created` label is earlier than that of the baseline, on either architecture, or when either label can't be read. It also fails when its `org.opencontainers.image.version` label is lower than that of the baseline, or doesn't start with a number while the baseline's does. The logic lives in [`.github/scripts/rollback-guard.sh`](.github/scripts/rollback-guard.sh). The promotion reads the stream tag again before it signs, and stops when the tag can't be read or isn't the baseline the checks used.

To roll back on purpose, add a line to [`mirror/allowed-rollbacks.txt`](mirror/allowed-rollbacks.txt) in the PR that changes the digest, and remove it once the rollback is promoted:

```
<digest the mirror serves> <digest to roll back to>  # reason
```

### Reports

Every run that checks entries ends with a `Mirror Report` job. Its summary has one row per entry: the gate mode, the result of each job and the number of fixable HIGH/CRITICAL findings per architecture. Failed jobs come first, with the step that failed and, for the vulnerability gate, the findings that blocked it. On PRs the same report is posted as one comment, which later runs update (PRs from forks only get the run summary). The `mirror-alert` issue lists the failing entries and steps of every failed run on `main`.

Each job uploads a small JSON report ([`job-report.sh`](.github/scripts/job-report.sh)), and [`mirror-report.sh`](.github/scripts/mirror-report.sh) renders them. The report is informational and separate from the required `Mirror Result` check, and the promotion never reads it.

Renovate keeps the digests in `mirror/images.yaml` current. It only refreshes digests and never moves an entry to another stream. Each entry gets its own PR, which merges automatically once the checks pass, so an image that fails doesn't hold back the others. Updates to the actions and tools the workflows use arrive as one PR a week and are not merged automatically: the VSA is trusted because `verify-promote.yml` on `main` signs it, so those changes get a review. The settings all my repositories share come from a [preset](https://github.com/curantes/.github/blob/main/renovate-config.json); automerge is decided here.

### Upstream Keys

The pipeline tries every `policy/keys/*.pub` and accepts an image when one of them verifies its signature, and one its SBOM attestation ([`verify-upstream.sh`](.github/scripts/verify-upstream.sh)). That allows a key rotation without a gap. When a new Red Hat release key is announced:

1. Add the new public key as `policy/keys/<name>.pub`. Take it from the Red Hat [product signing keys](https://access.redhat.com/security/team/key) page and check its fingerprint there. Keep the old key: digests that are already mirrored are signed with it.
2. Add the same key to [`policy/verify-hummingbird-mirror.yaml`](policy/verify-hummingbird-mirror.yaml): add another attestor and list it next to the existing one in the first validation (`[attestors.redhatRelease3, attestors.<new>]`), so that either key is enough. The `Policy Keys` check fails until the policy and `policy/keys/` contain the same keys.
3. Open a PR. A change under `policy/keys/` re-checks every entry, and the `Policy` workflow tests the policy in a cluster.
4. Tell consumers to update their copy of the policy.

Remove the old key, in both places, only when no mirrored digest you still support is signed with it.

### Why Grype (not Trivy)

Trivy doesn't recognise Hummingbird OS: it detects no OS and no packages, so it always reports zero vulnerabilities. Grype detects the `hummingbird` distro and its RPMs, and it is the scanner upstream recommends.

## Verifying Images

```bash
IMAGE=ghcr.io/curantes/hummingbird-mirror/go:1.27

# The original Red Hat signature and SBOM attestation (on the mirror). The
# signature is in cosign's older format; without --new-bundle-format=false,
# cosign looks for it only among the newer bundles.
cosign verify --new-bundle-format=false --key policy/keys/redhat-release3.pub --insecure-ignore-tlog "$IMAGE"
cosign verify-attestation --key policy/keys/redhat-release3.pub --insecure-ignore-tlog --type spdx "$IMAGE"

# Our approval (VSA), valid only when the promotion workflow on main signed it
gh attestation verify "oci://$IMAGE" --bundle-from-oci \
  --repo curantes/hummingbird-mirror \
  --cert-identity https://github.com/curantes/hummingbird-mirror/.github/workflows/verify-promote.yml@refs/heads/main \
  --predicate-type https://slsa.dev/verification_summary/v1
```

The VSA lists what was checked in `verifiedLevels`: `UPSTREAM_SIGNATURE_VERIFIED`, `UPSTREAM_SBOM_ATTESTATION_VERIFIED`, `SANITY_TESTS_PASSED`, and either `NO_FIXABLE_HIGH_OR_CRITICAL_VULNERABILITIES` (new stream) or `NO_VULNERABILITY_REGRESSION` (refresh). Its `vulnerabilityGate` field records the gate mode, the baseline digest, and the Grype version and database build date of each architecture's scan.

[`policy/verify-hummingbird-mirror.yaml`](policy/verify-hummingbird-mirror.yaml) is a Kyverno `ImageValidatingPolicy` that enforces the origin and our approval at admission. It needs Kyverno 1.20 or later. It requires Red Hat's SBOM attestation and a VSA with `verificationResult: PASSED`, signed by the promotion workflow on `main` in a run of this repository, for containers, init containers and ephemeral containers (`kubectl debug`), and doesn't look at the levels. It doesn't check the image signature itself, because Kyverno doesn't read signatures in cosign's older format from an image that also has attestations in the newer one. It relies on the promotion workflow for that, which verifies the signature before it issues the VSA. The [`Policy`](.github/workflows/policy.yml) workflow tests it in a kind cluster: a mirrored image must be admitted, and an unsigned artifact and an image without a VSA under the mirror path must be rejected, both in a new pod and as a debug container. A copy of the policy that expects another signing repository must reject the mirrored image.

The file also has a small ClusterRole. It lets Kyverno's reports controller read `pods/ephemeralcontainers`; without it the policy is enforced but reported as not ready.

A request to add a debug container covers the whole pod. If a pod is older than the policy, `kubectl debug` can therefore be refused because of an image that is already in it. Recreate the pod to debug it.

## Known Limitations

- The Red Hat SLSA provenance on `registry.access.redhat.com` can't be verified with their published keys. We verify their signature and SBOM attestation instead.
- The VSA records our checks as custom `verifiedLevels`. We don't claim an upstream SLSA build level.
- A mirrored image can have fixable HIGH/CRITICAL vulnerabilities. A refresh only has to be no worse than the digest it replaces, and vulnerabilities disclosed after promotion don't remove an image. Scan the digests you deploy.
- The rollback guard compares the build time and version labels, and only on a refresh. A later build with the same version label but older packages passes, and so does a first promotion, which has nothing to compare with. `static` has no version number, so only its build time is compared.
- The VSA means "passed our checks at promotion time". It doesn't expire and isn't withdrawn when new vulnerabilities are disclosed. VSAs issued before the regression gate carry `NO_FIXABLE_HIGH_OR_CRITICAL_VULNERABILITIES` and no `vulnerabilityGate` field.

## Running Tests Locally

The tools come from [`flake.nix`](flake.nix): run `nix develop`, or with nix-direnv `direnv allow` and then `nix-direnv-reload` if your direnv doesn't load it by itself. `nix flake check` runs the linters, `renovate-config-validator` and the script tests.

```bash
CONTAINER_ENGINE=podman tests/openjdk/test.sh registry.access.redhat.com/hi/openjdk:25-runtime 25-runtime
```

## Trademarks

Red Hat is a trademark of Red Hat, LLC, registered in the United States and other countries. Red Hat product names, such as Red Hat Hardened Images, are used here only to identify the upstream images, following the Red Hat [trademark guidelines](https://www.redhat.com/en/about/trademark-guidelines-and-policies).

The mirrored images are unmodified Red Hat images. They are distributed under the Red Hat Universal Base Image (UBI) EULA referenced in their `com.redhat.license_terms` label. This repository's Apache-2.0 license covers only its own code and configuration.
