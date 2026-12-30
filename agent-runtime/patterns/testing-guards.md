# Pattern: Testing Guards Like an Attacker

## Why

A guard tested only on the happy path proves that the happy path works. Every bypass in
[learnings.md](../learnings.md) was found by trying to break a guard that already had passing
tests.

## Three kinds of evidence per control

| Kind | Question it answers | Example |
|---|---|---|
| **Allowed** | Does normal work still flow? | `git status` runs; a read-only query runs; a draft PR opens without a card |
| **Refused** | Does the plain bad form stop? | `git push` asks; `cat .env` is refused |
| **Bypass** | Does every disguise stop? | `git -C r push`, `env X=1 git push`, `cat .en'v'`, `%2e%2e` |

A change to a guard is not done until all three kinds exist for it. Each review finding's
regression case lands in the same change as its fix, not later.

## Bypass classes to cover

| Surface | Classes |
|---|---|
| Shell | Quoting, escapes, `$` and substitutions, wrappers, global options, launchers, heredocs, environment variables, long commands, unknown operators |
| Paths | `..`, encoded `.` `/` `\`, double encoding, empty segments, NUL, symlinks |
| Tool arguments | Non-object arguments, string `"true"` against boolean, extra keys, batches that read then write, aliases (`main`, `master`, the real default) |
| Output | A secret split across fields, in an object key, JSON-escaped, in a large many-field payload |
| State | Session marks cleared over HTTP, a kill lifted by restart, an off switch switched back on |
| Hooks | Malformed input, decider down, decider slow past the deadline, unknown decision value |
| Mode | The same command in every approval mode gives the same guard decision |
| Identity | A forged `Authorization` header, a spoofed `User-Agent`, a tool that returns a sign-in code |

## Gate probe: positive, negative, baseline

Run an ID-numbered probe against the **built image**, not the source tree:

- **Positive rows.** Our servers load. The sandbox starts. The broker answers.
- **Negative rows.** A user-added server does not load. Bypass mode is unavailable. An
  unsandboxed command is refused. The shell cannot reach the broker port directly.
- **Baseline.** The same probe with the admin files removed. Every control row must now fail. A
  row that still passes is not testing what it claims.

## Wiring tests

For each hook: start the harness with the shipped settings and assert the hook is registered and
trusted. For each managed file: assert the harness reports it as loaded. An installed but
unregistered hook passes every unit test and guards nothing.

## What blocks a release

| Test kind | Blocks? | Reason |
|---|---|---|
| Guard tests (deterministic, no model) | Yes | They are the security claim |
| Gate probe on the built image | Yes | It proves the image carries the claim |
| Live tests with a model | Guard rows only | The rest is advisory. Models vary, and a flaky blocker teaches people to ignore red |
| Wording and layout tests | No | Not a principle |

Keep the blocking list as a data file of test names, one per line. Reclassifying a test changes
the file and reruns nothing. Waivers name the test, the commit, and the reason, and expire with
the release.

## Live tests assert one signal

A live test checks one measurable thing: a tool was called or not, a guard fired, a file exists,
a command was refused. It never judges free-form wording. Keep prompts short. Run targeted live
tests while iterating, and the whole live tier once per release.

## Reviews of control paths

- Run the AI review locally, before merge, and record a commit status on the reviewed head.
- CI checks only that a status exists and was set by a listed reviewer, read from the base
  branch. CI makes no AI call.
- A later commit carries the earlier review only if it touches no control path.
- Bound the rounds: after two, accept the remaining findings with a written reason, or route them
  to the maintainer.
- We retired a CI AI review and a benchmark gate. They blocked every pull request, and their
  false-alarm rate made them unreliable as gates.
