# Pattern: Guard Parsing That Survives the Shell

## Why

Native prefix rules such as "ask on `git push`" see only the leading words of a command. The
shell offers dozens of ways to run the same thing without those leading words. Every form below
got past a real guard at least once. **Parsing improves the experience. The sandbox is the wall.**
Use both, and never let a parser failure become an allow.

## The forms that slip past prefix rules

| Class | Examples | Fix |
|---|---|---|
| Global options before the subcommand | `git -C repo push`, `gh -R o/r pr create` | Strip global options from a per-tool table, then check the plain form |
| Wrappers | `env X=1 git push`, `sudo`, `nohup`, `timeout 5`, `xargs`, `bash -c '...'`, any shell | Peel the wrappers, then check what is inside |
| Quoted or escaped names | `cat .en'v'`, `c\at .env`, `"git" push` | Resolve quotes and escapes the way the shell does before matching |
| Dynamic names | `$X push`, `$(echo git) push`, backticks | Refuse when the static parts could spell a protected name |
| Launchers | `awk 'BEGIN{system("...")}'`, `find -exec`, `sed e` or `sed -f`, `less +` | Treat as code runners: ask in sessions, refuse in unattended runs |
| Heredoc into a shell | `bash <<EOF ... EOF`, here-strings | Refuse, or ask with the body shown |
| Environment that changes what loads | `PATH=`, `DYLD_*`, `LD_PRELOAD` | Refuse in every mode |
| Git config | `git -c alias.x='!sh' x`, `git config` writes, writes to `.git/hooks` | Refuse |
| Registry overrides | `--index-url`, `--registry=...`, abbreviations, flags after package names, `PIP_INDEX_URL`, `npm_config_registry`, `COREPACK_NPM_REGISTRY` | Judge whole words; unwrap fully quoted values; refuse other quoting or expansion |
| Unknown option before a subcommand | `tool --new-flag value push` | Evaluate both readings, with and without a value, and take the stricter |
| Very long commands | Beyond a few KB | Refuse unchecked rather than parse partially |

## The pattern

1. **Split** on `;`, `&`, `|`, newlines, subshells, and command substitution. An operator you do
   not recognize is a parse error, and a parse error refuses with reason `unparsed`.
2. **Peel** wrappers using a table of each wrapper's safe flags and operand flags.
3. **Normalize** each part to its plain form: global options stripped, quotes resolved.
4. **Ask the native checker** about the plain form, so one rule set decides. If the checker is
   missing, refuse.
5. **Name the plain form in the refusal**: "run `git push` instead". The user learns the rule and
   the agent stops retrying disguises.

In unattended runs, switch from a block list to an **allow list**: every part of the line must be
an allow-listed read or an allowed local change. Refuse globs, `$`, substitutions, heredocs, and
`~` other than the plain home path.

## Secrets in output: redact, then re-check

| Step | Rule |
|---|---|
| Redact the decoded strings | Redact the string values the model will read, not the escaped JSON text. Our first version redacted the escaped text and missed secrets in object-shaped results while reporting them clean |
| Secrets in keys | If a secret sits in an object key, withhold the whole output. A key cannot be replaced cleanly |
| Re-scan | Report "removed" only after a second scan of the redacted output finds nothing |
| Placeholders | `$X`, `<token>`, `{value}`, `%s` are not secrets. Test that they pass |
| Output validity | The guard's output is always valid JSON, including when it withholds |
| Time bound | A payload with many fields is withheld quickly rather than scanned slowly |

## Self-protection

Refuse, in every mode, any session command that: grants the session more access, saves
approvals, adds servers, plugins, or schedules, or writes to project instruction files,
`.git/hooks`, or `.git/config`, under any spelling. Normalize paths before matching.

## Proof

A table test per class above, with allowed, refused, and bypass rows. Every new name check ships
with its adversarial test in the same change. Run the suite in every approval mode and assert the
decisions are identical. The guard's answer must not depend on how permissive the session is.
