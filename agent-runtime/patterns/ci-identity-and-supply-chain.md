# Pattern: Secretless CI and a Verifiable Supply Chain

## Why

The image and bundle you ship run on every host with the agent inside. If the pipeline holds a
long-lived secret, or the image you scanned is not the one you pushed, every other control is
built on sand.

## Identity: OIDC per environment, one principal per job

| Rule | How |
|---|---|
| No stored cloud secrets | GitHub Actions OIDC, with `id-token: write` only on the privileged job |
| Start with no permissions | `permissions: {}` at the top of every workflow; grant per job |
| One principal per job | The image principal can push one image to one schema. The control principal can write only the control file. The release principal can publish only the bundle |
| Pin the federation subject to an environment | Each privileged job runs in its own GitHub environment with a branch or tag policy, a required reviewer, and admin bypass off. The federation policy trusts only that environment's subject, so no other workflow or branch can sign in as that principal |
| Rotate by replacement | Create the new federation policy, prove a green run, then delete the old one |
| Enforce gates outside the PR | Put required checks in repository rulesets, and read gate lists from the base branch. A gate defined in workflow text can be edited by the pull request it is gating |

```yaml
permissions: {}
jobs:
  publish:
    environment: control          # approval required, admin bypass off
    permissions:
      contents: read
      id-token: write
    runs-on: <protected-runner-group>
```

## Inputs: pin everything that runs

| Input | Pin |
|---|---|
| Base image | By digest |
| Downloaded binaries | Checksum in the repo, checked before use |
| npm | `npm ci --ignore-scripts` from a lockfile |
| Python | `--require-hashes` |
| Actions | Full commit SHA, not a tag |
| The scanner itself | Digest-pinned and signature-checked. Scanners have been compromised. Run it with only the exported image mounted |

## Build once, check identity, then push

Build one image and record its ID. Run the container checks and the scanner against it, then
re-check the ID immediately before push. The bug this prevents: an earlier pipeline built twice,
scanned the first build, and pushed the second.

## Scanner gate with expiring exceptions

- Block fixable Critical and High findings before push.
- Exceptions are per CVE and per path, with an expiry date and a reason. An expired exception
  fails the build.
- Rescan daily from the SBOM, because new CVEs land on old images.
- Scan the built image, not the bare base. The build applies updates: a pinned base showed
  fixable Highs that the built image did not have.

## Attest and verify

```bash
# release workflow: actions/attest-build-provenance on the bundle and the installer
# installer, before unpacking:
gh attestation verify bundle-vX.Y.Z.tar.gz --repo <org>/<repo> \
  --signer-workflow <org>/<repo>/.github/workflows/release.yml
```

Install nothing that fails verification. Unpack refuses entries outside the package folder. The
release tag must name a commit on the base branch.

## Content the agent will load: skills and plugins

| Check | Limit |
|---|---|
| File types | No symlinks, devices, binaries, or hidden files; names match a plain pattern |
| Size | Per-file and per-bundle caps, plus a file-count cap |
| Secrets | Pattern list (cloud keys, forge, chat and cloud tokens, `sk-` keys, private key headers, JWTs, long quoted `password=` values). Report the file and line, never the value |
| Public skills | A user yes and a pinned commit |
| Repo history | gitleaks over full history on every PR |

## Traps from real runs

- **GitHub runs steps with `bash -e`.** A failing cleanup call ended the gate step early, with no
  report. Use `set +e` in gate steps and report the result explicitly.
- **Runner disk.** The scanner needed more space than a default runner had. Remove preinstalled
  toolchains first.
- **Org IP allowlists** refused token calls from hosted runners. Plain HTTPS downloads with
  checksum pins avoided the forge API entirely.
- **Enabling CI runs every workflow in the repo.** Review workflow changes as draft PRs before
  merge.
