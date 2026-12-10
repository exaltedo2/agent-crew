<!-- The shared board of the project: every lead chat reads and writes it. Not a log: delete finished items.
Caps: 50 lines and 5000 characters, one item per line under 200 characters. Only the CURRENT situation lives here:
rules, lasting decisions and must-not-forget facts go to a shared note .claude/team/shared/<topic>.md with
for: [lead] (printed at every start and after each compaction); finished items go to state-archive.md or are deleted.
Each chat's own work and running agents live in .claude/team/chats/<chat-id>.md, not here.
After a compaction this file is the base; the summary's newer part wins, then rewrite this file. -->

# Session state (shared board)

## Goal

<!-- the project's current goal, one or two lines -->

## Open tasks

<!-- - [ ] task, owner: <chat-id>, branch/PR   (no owner: free for any chat to take) -->

## Messages

<!-- between chats: - @<chat-id> from <chat-id>: text. The receiver deletes the line once handled. -->

## Pending hire

<!-- team_autonomy auto only: an agent whose file PR is open (it counts as the one trial agent).
     agent | PR link | date. Delete the line when the PR is merged or closed. -->

## Pending decisions

<!-- Decisions waiting for the user, each with the current default. -->

## Index

<!-- topic -> file, one line each. Knowledge lives in its own file; this is only a pointer. -->

updated: never
