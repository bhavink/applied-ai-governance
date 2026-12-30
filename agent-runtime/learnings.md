# Learnings: What Broke, What We Reversed

Each row records what happened, what we changed, and the rule we now follow. These come from two
governed coding-agent platforms we built and ran: a launcher that wraps a coding-agent CLI on
developer laptops, and a managed sandbox host per user. Dates are the month the change landed.

## Guards and parsing

| When | What happened | What we changed | The rule |
|---|---|---|---|
| 2026-11 | `git -C repo push` and `env X=1 git push` got past native prefix rules | Normalize to the plain form, then ask the native checker | Prefix rules miss wrapped forms. Normalize first |
| 2026-11 | `cat .en'v'` read a credential file past a name check | Resolve quotes and escapes the way the shell does | Every name check ships with adversarial tests |
| 2026-11 | Registry overrides set through an environment variable or `--flag=value` got past the native flag rule | Guard every form: flags, abbreviations, variables | Native rules see only the leading flag form |
| 2026-11 | A hook was installed but no profile registered it | A wiring test for every hook | A guard without a wiring test is decoration |
| 2026-12 | Redaction ran on the escaped JSON text. Object-shaped results kept their secrets and were still reported clean | Redact the decoded strings, withhold when a key holds a secret, re-scan before reporting | Redact what the consumer reads, and verify before claiming success |
| 2026-11 | A session could switch itself to full access mid-run, and the bridge still held the launch-time mode | Read the mode on every turn. A full-access turn counts as "may not have asked" | Never trust a mode captured at launch |
| 2026-12 | A planted `jq` on `PATH` could have switched a shell guard off | Call helpers by an absolute path from a directory the sandbox cannot write | The guard's own dependencies are attack surface |

## Approvals and writes

| When | What happened | What we changed | The rule |
|---|---|---|---|
| 2026-11 | Routine steps asked too often, and users went looking for ways around the guards | Redesigned the defaults before adding policy | Friction drives bypass. Design the default first |
| 2026-11 | Saved "allow for all sessions" on write tools was reversed after a security review | Every write to a shared system asks, every time | A person approves each write that other people will see |
| 2026-12 | Approval cards every few minutes meant people stopped reading them | Exact-argument no-ask rules for low-impact writes nobody else sees, plus session marks that bring the card back | Approval fatigue is a security failure. Spend asks where they matter |
| 2026-12 | A hard block on external recipients was built, then dropped | External recipients ask instead | Refuse only what is never legitimate. Ask about the rest |
| 2026-11 | Two read-only-looking catalogs were left off the outside-content list | Added them | If other people wrote the text, it is outside content |
| 2026-11 | Unreviewed MCP tools could be saved as ordinary approvals, and a server's own `destructiveHint` was trusted | Unknown tools get the strictest class; delete-like names can never be saved | Unknown means strictest. Annotations from the server are claims, not evidence |
| 2026-12 | A forge API merge could skip required reviews for admins | The broker checks mergeability itself and never uses a bypass | Do not inherit an admin's override path |
| 2026-11 | Native memory stored content from connector reads | Memory writes off for any session that read outside content | Memory is a write. It persists injection across sessions |

## Platform and sandbox

| When | What happened | What we changed | The rule |
|---|---|---|---|
| 2026-12 | The platform rewrote `/etc/hosts` at boot, and custom broker host names stopped resolving after a restart | Numeric loopback addresses everywhere | Do not depend on files the platform owns |
| 2026-12 | The sandbox root reset on every start; only the home directory persisted | State moved to home; permissions re-applied on start | Find out what survives a restart before you store anything |
| 2026-12 | The platform ignored the image's start command | A setuid launcher run by the client after each start | Verify who is PID 1 |
| 2026-12 | Idle detection counted only outside API calls, so a working agent looked idle | The broker keeps its own host awake while a session works | Idle signals are a design input |
| 2026-12 | An idle stop after one hour cut sessions off mid-pause | Raised the default, with bounded user choice | Measure real pauses before setting timeouts |
| 2026-12 | A "no plugin hooks" flag also dropped the orchestrator's own hooks, which broke approvals | Dropped the flag; one reviewed marketplace, with a warning on plugins that carry hooks | Test a hardening flag against everything that shares the surface |
| 2026-12 | Users could attach arbitrary public MCP servers through the orchestrator API | Codex MCP allowlist by exact URL; the relay left out of the Claude Code config | Every path that adds a tool is a path to close |
| 2026-12 | Codex ran a command outside its sandbox when the model asked | Granular approvals with sandbox approval off, locked in `requirements.toml` | Lock the escape, not just the default |
| 2026-12 | Node ignored `HTTPS_PROXY`, and package downloads failed inside the sandbox | `NODE_USE_ENV_PROXY=1` in managed env | Proxy-unaware tools break rather than leak. Find them before users do |
| 2026-12 | Setup ran through a login shell, which executed user-writable profile files | `bash --noprofile --norc -c` for every in-sandbox exec | A login shell is a code path the agent controls |
| 2026-12 | The orchestrator's policy hook did not reach one harness's executor | That harness stays off the picker until its controls are verified | A layer covers only what passes through it. Map coverage per harness |
| 2026-12 | A vendor's built-in mail policy matched fixed tool names, which did not fit our prefixed MCP tools | Our own rule table; the vendor policy left for later | Check that a built-in policy matches your tool names before relying on it |
| 2026-12 | An agent-shown device code could phish the user through a look-alike page | Codes only in a fixed session notice | Text the user acts on never comes from the model |
| 2026-12 | Our own package age gate was ours to maintain | Replaced by the platform's screening registry proxy | Retire custom controls when a maintained one is at least as strict |
| 2026-12 | Measuring before restricting showed the real destinations | A dry-run network policy (log everything, block nothing) before enforcing | Log first, then restrict |

## Release and process

| When | What happened | What we changed | The rule |
|---|---|---|---|
| 2026-12 | A gate's workflow file could be edited by the pull request under review | Gates enforced in repository rulesets, with lists read from the base branch | Workflow text is not a control |
| 2026-11 | A CI AI review and a benchmark gate blocked every pull request and were unreliable | Removed; local review on control paths instead | Remove a noisy check with no owner. Do not tune it forever |
| 2026-11 | Each review pass found something new | Two bounded rounds, then accept with a written reason | Bound review; record the residue |
| 2026-11 | Reclassifying one live test forced a full live-tier rerun | The blocking list became a data file mapped to a fast tier | Classification is data |
| 2026-11 | A fail-closed central pause would have blocked every user during an outage of the file host | Fail open, with a daily visible warning | Choose the failure direction per switch, and record the trade |
| 2026-12 | The pipeline built twice and pushed an image other than the one it scanned | Build once; check the image ID before push | Ship the artifact you tested |
| 2026-12 | A failed cleanup call silently ended a gate step under `bash -e` | `set +e` in gate steps, with an explicit result | A gate that can exit quietly reports nothing |
| 2026-11 | Docs drifted from the shipped data: written limits differed from the defaults, and two docs disagreed on what was logged | Each claim tied to a test or a source line; tables generated from data | Doc drift on controls is a real failure mode |
