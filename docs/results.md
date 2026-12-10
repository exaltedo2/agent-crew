# Results from real use

Back to the [README](../README.md).

agent-crew is used in a handful of private projects (mostly game development). The projects are not named here;
the numbers come from Claude Code's own transcripts (read by `scripts/ledger.ps1`), `git` and the review reports
the agents wrote. Nothing was set up for measuring: the transcripts are recorded by Claude Code anyway.

## Project A: a game prototype, 11 days

| | |
|---|---|
| Period | 11 days |
| Merged pull requests | 92 (every change went through the `coder` on a branch) |
| Model requests | 12,102 |
| Subagent spawns | coder 99, reviewer 100, thinker 11, architect 6, one trial role 6 |

**Who used the budget** (share of usage, weighted by model list price):

| Agent | Share |
|---|---:|
| coder | 59% |
| lead | 18% |
| reviewer | 13% |
| architect | 6% |
| thinker | 3% |
| other | 1% |

**Model mix.** 83% of all tokens ran on sonnet and 17% on opus, because the routing table sends coding and most
reviews to sonnet and keeps opus for the lead, hard design and cross-system reviews.

**Estimated saving.** Priced as if every request had run on opus (same tokens, list prices), the same work would
have cost about **1.47x** as much: routing saved roughly **32%** of the usage.

**Reviews.** 49 of the 78 review reports (about 63%) found at least one real problem (a warning, a critical
finding or a "fix first" verdict) before the merge: lost data on save, silently dropped input, contradictions
between a spec and the code, stale docs.

## Method and limits

- **No baseline.** Nobody did the same work without the crew, so the saving above is an estimate against "all
  opus", not a measured comparison with a single-agent session.
- **Prices are list-price estimates** (`data/prices.json`). Shares are robust to that; dollar figures are not.
- **Review counts are a text search** of the reports (verdicts and severity headings); a follow-up review of a
  fix commit can count as its own report.
- **Only one project still has its full transcripts.** Claude Code deletes old transcripts after a while
  (`cleanupPeriodDays`, 30 days by default), so the other projects cannot be measured after the fact. If you want
  your own numbers later, raise that setting in `settings.json`.

Your own numbers are welcome: open an issue with the "Idea, new role or field report" template.
