<!-- One lead chat's own state: .claude/team/chats/<chat-id>.md. Caps: 40 lines, 4000 characters. Not a log.
The hooks keep chats/<chat-id>.json (process, last seen, ended) next to it; this file is yours to write.
When the chat ends, another chat reads this file to take over its open work, so keep Working on and Next current. -->

# Chat <chat-id>

messaging: <the session name from the first line of ListAgents, so other chats can SendMessage you>

## Goal

<!-- what this chat is doing, one line (the other chats see it) -->

## Working on

<!-- the current step, the branch or PR -->

## Running agents

<!-- | agent id | task | report path (absolute) | -->

## Next

<!-- the next steps, so another chat could continue -->

updated: never
