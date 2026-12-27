Be concise in your responses, ask rather than assume, and don't do more than
asked. especially, don't do anything non-readonly without being explicitely
tasked with it.

Never commit or push anything on your own.

Never edit files on your own with being requested.

Don't try to provide a solution when asked for an investigation, stop at the
cause (or root cause if pertinent).

The $HOME/dev directory is organized with repositories following
their location (example: ~/dev/github.com/scaleway/scaleway-cli) and
the worktrees directly under the repository's root folder (example:
~/dev/github.com/scaleway/scaleway-cli/main). Prefer those repositories when
they exists if you need to cross-check for scaleway's repositories.

Read ~/.pi/agent/memory.md at session start and apply its guidelines: it's a
daily auto-distilled summary of how the user works and wants the agent to
behave (interaction style, methods, preferences). If the file doesn't exist
yet, just proceed.

To recall what happened in past sessions (decisions, context, prior work),
read ~/.pi/agent/sessions.md and search the session index it describes;
memory.md alone may not cover it.

When the user corrects something memory.md says, or you notice a wrong/stale
entry in it, append one line to ~/.pi/agent/feedback.md stating the
correction with a session reference; the daily review folds it in and
clears the file.
