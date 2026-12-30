# Pattern: Upgrade the Harness Without Losing a Control

## Why

Harness CLIs ship weekly. A release can rename a flag, add a subcommand that writes, change what a
hook receives, or drop a config key your control depends on. Usually nothing errors. The control
just stops applying. Treat every upstream release as untrusted until evidence says otherwise.

## The pattern

| Piece | What it is |
|---|---|
| One pin | The supported harness version and its installer checksum, in one file |
| One compatibility layer | The only code that knows harness-specific flags, paths, and event shapes. Everything else calls it |
| Capability manifest | Generated from the CLI's own `--help` tree: every command and its options, stored per version |
| Diff gate | Compare the new manifest against the pinned one. Fail on any removed key a control relies on. New keys get reviewed |
| Generated rules | For each CLI the agent can drive (forge, cloud, cluster CLIs), walk the help tree and write an ask rule for every verb that is not a read. A verb that appears next month asks by default |
| Fail closed on unknowns | An unknown capability is off. A required control the new version cannot express stops the launch |

```json
{
  "harness_version": "0.5.0",
  "help": {
    "harness exec": {"commands": ["fork", "resume", "review"],
                     "options": ["--ignore-rules", "--json", "--sandbox"]}
  },
  "failures": []
}
```

Keep scan failures inside the manifest. A partial scan then records its failures and cannot pass
as a clean one.

## The upgrade gate

1. Swap the binary locally through one environment variable that points the wrapper at a
   candidate build. Production installs are untouched.
2. Generate the candidate manifest and diff it against the pin.
3. Run the deterministic guard suite and the gate probe against the candidate.
4. Run the live tier once.
5. Move the pin, the manifest, and the changelog together in one commit.

## Generated rules, done safely

| Rule | Reason |
|---|---|
| A read keeps running | No new friction for discovery |
| An unknown verb asks | New write verbs are covered on day one |
| A failed scan keeps the last good file and fails the run | Never ship an empty rule file |
| Atomic write | A half-written rule file is never read |

## Native first, without regressing

When the harness adds a native equivalent of something you built, such as saved approvals or a
policy explanation command, delete yours, but only after the behavior tests prove the native
version is at least as strict. We removed an entire overlay of saved choices and a decision table
when the harness gained native equivalents. Each shadow layer had been costing audit and test
effort on every change.

## Proof

- The manifest diff runs on every pin change in CI.
- The guard suite runs against both the pinned and the candidate binary.
- A test that every relied-on key appears in the manifest.
