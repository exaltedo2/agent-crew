# Models and the cost ledger

Back to the [README](../README.md).

## Models

Models are handled by **family**, never by exact version. `data/prices.json` has one entry per
family (`opus`, `sonnet`, `haiku`, `fable`), each with `match` words and prices. A model id is
priced by an `overrides` entry with the longest matching prefix first (for example older Opus
versions at higher prices), else by the family whose word appears in the id (case-insensitive:
`claude-opus-5-6`, `opus` and `claude-3-5-sonnet-20241022` all work). A **new version of a known
family needs nothing**.

A **whole new family** is data too. If a model's family is unknown, the ledger prices it with the
`default` entry (a rough mid-tier weight), prints ONE warning naming the model, and carries on.
To price it properly, add the family to `~/.claude/team/prices.local.json`, which is merged over
`data/prices.json` and survives updates:

```json
{ "families": { "zephyr": { "match": ["zephyr"], "input": 4.0, "output": 20.0,
                            "cache_write_5m": 5.0, "cache_write_1h": 8.0, "cache_read": 0.4 } } }
```

If two families match one id, the first in file order wins (the base file before the local one,
so a local family cannot take over an id a base family already matches; put the id in an
`overrides` prefix instead). A local file can add or replace entries but cannot delete a base
entry. A malformed local file, or an entry without all five numeric prices (or without `match`),
is skipped with a warning; the ledger never crashes on it.

(`families` entries add or replace by name, `overrides` entries are added, `default` replaces
the default.) Model names in `USER.md` and `routing.md` are free-form aliases, whatever Claude
Code accepts; nothing validates them, and `scripts/check-team.ps1` only warns when a routing row
names a model that is not in USER.md "Available models" and has no Fallback.

**Optional models.** `USER.md` lists "Available models" (default `opus, sonnet, haiku`) and
"Never use". The lead uses only available models; a routing row with an unavailable model uses
its Fallback column. To enable `fable`: add it to Available models and keep the two optional
`fable` rows in `routing.md`. `fable` is an official model alias in Claude Code; `data/prices.json` prices it at the
Claude Fable 5.2 list price (Claude Mythos is priced the same).
The maintainers use Claude Pro, where `fable` is not available, so it has never run as the lead or as a
subagent; on a plan that has it you can switch to it as above, or ask the lead to use it for a job: the user's direct
request wins over "Available models" (a model under "Never use" needs one confirmation).

**Settings that override routing.** `CLAUDE_CODE_EFFORT_LEVEL` beats every agent's and every call's effort;
`CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1` beats every model (`CLAUDE_CODE_SUBAGENT_MODEL` alone only fills in
where nothing else sets a model). **Agent teams:** with `CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`, named
subagent calls may launch as teammates (different cost, no resume, plans approved automatically). agent-crew
expects that flag off. `check-team` warns when any of these is set, in the environment or in the `env` block
of the user or project `settings.json`.

**Agent frontmatter guards.** `scout` has `omitClaudeMd: true` (it only looks things up, so it skips
CLAUDE.md) and `scout` / `optimizer` / catalog `reviewer` have `maxTurns` (40 / 80 / 80) as a runaway guard.
The `maxTurns` values are guesses: raise them if an agent is cut off on a legitimate task.

## Cost ledger

```powershell
powershell -NoProfile -File ~\.claude\agent-crew\scripts\ledger.ps1 -Project . -Alias bug-hunter=reviewer -Since 2026-10-01 -Format md
```

Reads the project's transcripts under `~/.claude/projects/<slug>/` (main sessions and
`<session>/subagents/agent-*.jsonl` with their `.meta.json`), removes streaming duplicates per
request id, and sums input, cache write (5 min / 1 hour), cache read and output tokens per
agent type, model and effort, with spawn counts and an **estimated** cost. `-Format table|json|md`.
The slug is the project path with every non-alphanumeric character replaced by `-`; Claude Code
shortens and hashes very long paths (over about 200 characters), which this does not handle.

**Share of usage.** By default (`-Mode usage`) every table has a `Share %` column (the row's cost
weighted by model price, over the total) and no dollar figures, which fits subscription limits.
`-Mode cost` adds the estimated dollars and total; use it only if you pay per token. The JSON
format always carries both.

Honest limits: a request that appears in both a main and a subagent transcript is counted once and
attributed to the subagent; transcript lines that PowerShell 5.1 cannot parse (for example over 2 MB)
are NOT counted, and the output starts with a warning with their number; fast-mode prices are not
modelled, and prompt-length prices only for entries with a `long_prompt` (see below).

**Prices are list prices, checked 2026-12-22.** `data/prices.json` holds the Claude API list price
of each family's newest version, with older versions at another price as overrides (see
[Models](#models)). Prices change: check <https://platform.claude.com/docs/en/about-claude/pricing> before trusting a
dollar figure. Token counts are exact.

- An override can list exact ids in `ids` (for example `claude-opus-5`, which a prefix would also match
  `claude-opus-5-6`); an exact id wins over any prefix.
- Bedrock ids (`us.anthropic.claude-haiku-4-5-20251001-v1:0`) and Vertex ids (`claude-opus-4@20250514`)
  are normalized before matching.
- An entry can carry a `long_prompt` (`over_tokens` plus the five prices): a request whose whole prompt,
  cache reads and writes included, is over `over_tokens` pays those prices. Haiku 5.5 uses it (over 100K).
- Overrides are checked before families. A `fable` (or other) family in your `prices.local.json` does
  not reach ids that a shipped override covers (such as `claude-fable-5-1`); price those with an
  `overrides` entry instead.
- Fast mode and the `inference_geo` surcharge are not modelled.
