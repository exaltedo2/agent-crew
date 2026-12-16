# Autonomous team (opt-in)

Back to the [README](../README.md).

## How it works

By default (`team_autonomy: ask`) the lead only proposes hiring or retiring an agent and waits for
your one-line OK. Set `team_autonomy: auto` in the front matter of **`~/.claude/team/USER.md`** and the
lead changes the team itself and tells you one line per change. `auto` takes effect only from the
user-level file: a project's `.claude/team/PROJECT.md` can only restrict it (`team_autonomy: ask` turns it
off for that project; `auto` there has no effect, so a cloned repository cannot enable unattended
changes). A missing, empty or unknown value means `ask`.

- **Hire** when a trigger fires: the same 300+ word paste in 3+ briefs, a failure class that keeps
  slipping through, or a roster "Candidates later" condition that became true (for example
  "ui-reviewer once screens exist"). The agent starts as `trial`, its hire date goes in the roster's `Since`
  column, and its row is added in the same change as its agent file. At most one trial agent at a time, and
  the 7-agent cap holds. A name retired automatically is not hired again for 10 merged features without new
  evidence (recorded in `routing.md` Evidence).
- **Trial guardrails.** A trial agent gets only small or medium jobs: one bounded task, sonnet / medium
  at most, never opus, xhigh or max (`check-team` warns when its agent file sets more). A big job for it
  (cross-system, opus or high effort, a long run) needs your one-line OK, the only question during a trial.
  Its weighted share of **all** usage since its hire date (`ledger.ps1 -Since <Since>`) must stay at or
  under 10%, or the lead retires it.
- **Judgement after 3 trial uses** (at the retro or right away): did it catch the failure class, remove
  the repeated paste, and cost less than the baseline? The lead marks it `kept` or retires it, and tells you.
  A trial with fewer than 3 uses after 5 merged features or 14 days is judged on what exists (unused: retired);
  `check-team` warns about a trial older than 14 days.
- **Retire** an agent the lead hired itself by the `crew-retire` criteria (0 spawns in 5 merged features
  counted since the hire, or redundant) without asking. Retiring means the agent moves from Active to the
  roster's Retired list (reason, where its knowledge went) and is no longer routed to; **its file stays**
  and deleting it still asks you. Core agents, the roles `crew-bootstrap` created (they start as `kept`) and
  any agent you approved are never retired without asking.
- Each automatic change gets one line under `routing.md` Evidence (what, why, cost). Until the next session
  a new agent runs as a stand-in (no restart needed).

`check-team` accepts the key, warns when `PROJECT.md` sets `auto` (ignored) or any value other than `ask` /
`auto`, prints an INFO when `auto` is in effect, and warns when more than one agent is `trial`, when a trial
is older than 14 days or has no valid `Since`, and when a trial agent's file sets a model above sonnet or an
effort above medium. With `ask` the flow is the same as before, apart from those warnings, the new
"Candidates later" hire trigger and the stricter wording of retiring (see the changelog).
