# Shared notes

Knowledge that several agents need, kept once instead of pasted into every brief or copied into
every agent's memory. One short file per topic: `.claude/team/shared/<topic>.md`.

```
---
for: [all]                 # or [coder, reviewer]: agent names; `all` = every agent and the lead
description: one line, what the note is about
---
- the facts or rules, short
```

- The SubagentStart hook gives each subagent the notes whose `for:` names it or `all`; the SessionStart
  hook gives the lead the notes for `lead` or `all`. This file (README.md) is never passed on.
- Caps: the `for: [all]` notes 60 lines in total; the notes one agent receives 150 lines or about 9000 characters. Over a cap the
  hook passes the notes that fit and lists the rest by path. `check-team` warns about caps, missing
  front matter and names that match no agent.
- A rule that already has a home in the project's docs stays there: the note points to the doc.
- When a note replaces copies in agent memories or role files, leave a one-line pointer there.
- The lead writes these files; agents report a wrong or outdated note in their reply.
