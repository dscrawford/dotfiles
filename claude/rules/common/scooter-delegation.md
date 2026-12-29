# Scooter: Delegate Harder Tasks

The `scooter` MCP server (`mcp__scooter__*`, load via ToolSearch when deferred)
hands work to a Scooter agent that runs in its own sandbox, files it as a card
on the kanban board, and keeps going after this session ends.

It signs in only with the personal API key in `~/.config/scooter/api-key`
(Scooter's Settings → API keys) and needs no Emacs. If a tool says the file is
missing, ask the user to create a key and save it there. A key reaches
only the owner's conversations and can't approve anything: approvals stay in
the web UI. If a tool reports the key was refused, tell the user to make a new
one; never print the file.

## When to delegate

Delegate with `mcp__scooter__scooter_delegate_task` when a task is separable
from what the user is doing here and any of these hold:

- It ends in a PR on a repo the sandbox can clone (fix, feature, refactor),
  and the user doesn't need to watch each step.
- It mostly waits: CI, a cluster rollout, a long build or test suite.
- It's an investigation with a clear question that would take many tool calls.
- The user lists several independent follow-ups: one card each.

Keep it here when it touches this machine (local files outside a repo, Emacs,
NixOS switches, hardware), needs the user's judgment at each step, or is
quicker to finish than to brief.

When the user asked for something specific and the split isn't obvious, ask
with AskUserQuestion before delegating. Follow-up work you spotted yourself
may be delegated without asking. Say which cards you created either way.

## Writing the task

The task text is the agent's entire brief. It has no memory of this session.
Include:

- the repo (owner/name) and branch, or the cluster and namespace
- what you found: file paths with line numbers, log lines, issue/PR numbers
- what done looks like ("PR open with a regression test", "root cause written
  up and filed")
- constraints from the user (conventions, what not to touch)

Give it a short `title`, and a `description` saying what the card is for and
what done looks like.

## Following up

- `scooter_get_conversation` returns a card's status, its note and the agent's
  last reply. `scooter_list_boards` gives an overview of the board.
- Answer a card's question or redirect it with `scooter_send_message`.
- Don't poll in a loop. Check when the user asks, or once at a natural
  checkpoint.
