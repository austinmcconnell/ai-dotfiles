# AI Tool Configuration

Shared AI tool assets that are distributed to multiple tools by `install/ai-tools.sh`.

## Directory Structure

```text
etc/ai/
├── hooks/      Shared lifecycle hook scripts (wired by Kiro agent JSON and Claude settings.json)
├── prompts/    Reusable prompts (clipboard-based, tool-agnostic)
├── skills/     Workflow definitions (SKILL.md format)
├── steering/   Always-on coding principles and conventions
└── usage/      Claude Code statusline scripts and SQLite schema for token/cost tracking
```

`hooks/` and `usage/` are not distributed by `install/ai-tools.sh`: the tool configs call the
scripts in place through `$AI_DOTFILES_DIR` (see `etc/ai/usage/data-model.md` for the usage store).

## How Distribution Works

`install/ai-tools.sh` reads from these directories and generates tool-specific output:

| Tool                  | Skills                           | Steering                                                                                                            |
| --------------------- | -------------------------------- | ------------------------------------------------------------------------------------------------------------------- |
| kiro-cli              | Symlinked to `~/.kiro/skills/`   | Per-file symlinks under `~/.kiro/steering/<domain>/`, loaded via `file://~/.kiro/steering/` resources in agent JSON |
| Claude Code           | Symlinked to `~/.claude/skills/` | Symlinked per domain into `~/.claude/rules/`, plus a slim pointer `CLAUDE.md`                                       |
| Codex (disabled)      | Symlinked to `~/.codex/skills/`  | Reads AGENTS.md (no adapter needed)                                                                                 |
| Cursor (disabled)     | Symlinked to `~/.cursor/skills/` | Generated as `.mdc` files in `~/.cursor/rules/`                                                                     |
| Gemini CLI (disabled) | Symlinked to `~/.gemini/skills/` | Concatenated into `~/.gemini/GEMINI.md`                                                                             |

Rows marked `(disabled)` are fully wired in the `agent_config` registry (`install/ai-tools.sh`) but
commented out of `ENABLED_AGENTS`. That array gates both skill and steering distribution here; see
`install/README.md` for the current set and how to change it.

## Prompts

Tool-agnostic analysis and workflow prompts managed via the `ai-prompt` shell function. Copied to
clipboard for use with any AI chat service. See `ai-prompt help` for usage.

## Skills

Structured workflow definitions following the SKILL.md format (name/description frontmatter plus
step-by-step instructions). Organized by category:

- `ansible/` — Ansible role, playbook, and project workflows
- `shared/` — cross-cutting (commit messages, todo management)
- `development/` — coding workflows (specs, implementation, pre-commit)
- `kiro/` — Kiro CLI skill authoring (loaded by every kiro agent)
- `documentation/` — doc creation and review
- `operations/` — AWS and Kubernetes operations
- `research/` — structured research creation and verification
- `scrum/` — JIRA operations, story writing, sprint workflows

## Steering

Always-on principles that guide AI behavior. Organized by domain:

- `code/` — python, shell, git, testing conventions
- `github/` — PR, issue, code review, actions conventions
- `security/` — env file protection, best practices
- `shared/` — rules common to every agent: skill-loading triggers, guardrails, model gates, writing
  style
- `documentation/` — content ownership, formatting, link and mdBook conventions
- `scrum/` — JIRA operations, sprint conventions
- `datadog/` — observability and UST conventions
- `ansible/` — Proxmox automation conventions
- `kiro/` — Kiro CLI conventions (loaded by every kiro agent)

These are the *source of truth*. Each tool consumes them differently (kiro-cli reads them through
`~/.kiro/steering/`, a real directory of per-domain directories holding per-file symlinks (plus any
host-local overlay docs), referenced by `file://~/.kiro/steering/` resource globs in each agent
JSON. Cursor gets `.mdc` files, Claude gets symlinked rule dirs, Gemini gets a concatenated markdown
file).

### Why Some Steering Is Universal and Some Is Per-Persona

`install/ai-tools.sh` only ships `code`, `github`, `security`, and `shared`
(`UNIVERSAL_STEERING_DOMAINS`) to every session on every tool. `datadog`, `ansible`,
`documentation`, and `scrum` are deliberately left out — not an oversight, but a consequence of a
structural asymmetry between the distributed tools:

- **kiro-cli** has no "main session" distinct from its agents — every invocation is an agent, and
  each agent JSON declares its own `resources` array. Steering scoping is native and per-invocation
  (`jira.json` only pulls `scrum/`, `datadog.json` only pulls `datadog/`). That's why kiro-cli's
  entry in `install/ai-tools.sh` is a `symlink:` tree build covering every steering domain: Kiro
  never needs a universal/domain-specific split, because each agent already filters at load time.
- **Claude Code's main session, Cursor, and Gemini CLI** have exactly one always-on global context
  surface with no runtime scoping (`~/.claude/rules/` + `CLAUDE.md`, `.mdc` files with
  `alwaysApply: true`, `GEMINI.md`). Claude's four custom subagents
  (`docs`/`jira`/`datadog`/`ansible`) claw back Kiro-style scoping by having their domain steering
  inlined into the generated persona files, but the main session — and Cursor and Gemini entirely —
  have no equivalent. Whatever a generator writes there loads on *every* session, forever.

Because three of the five tools can't filter downstream, filtering has to happen at distribution
time instead: `UNIVERSAL_STEERING_DOMAINS` is that preselected "safe for any session, any tool" set.
Specialist domains stay out because they'd otherwise pollute a plain coding session on the tools
that can't scope them away.

This asymmetry exists because this repo's AI tooling was originally designed around kiro-cli's
per-agent resource model (see `etc/kiro-cli/README.md`); tools without that concept — added later —
inherited a distribution script that had to invent a static substitute.

### Auditing Across Tools

Claude Code is now the primary tool. Kiro CLI stays in sync where its model allows, and each tool
keeps features the other lacks: Kiro has knowledge bases and per-agent resource scoping, and Claude
Code has the usage store, the advisor, and the `doubt-reviewer` persona. Most differences between
the two setups trace back to the asymmetry above. Kiro scopes steering by agent. Claude Code scopes
it by file path through `paths:` frontmatter, with personas (`claude --agent <name>`) as an opt-in
exception. When an audit compares the tools:

- Classify each gap as Kiro only, Claude Code only, or both.
- Treat a feature that only one tool supports as intended, not as a defect.
- Do not recommend removing a feature from one tool only because the other tool cannot match it.

## Adding Things

| To add a...  | Create                                                       | Then re-run                                                                |
| ------------ | ------------------------------------------------------------ | -------------------------------------------------------------------------- |
| Skill        | `etc/ai/skills/<category>/<name>/SKILL.md`                   | `install.sh` (re-links skills for each enabled tool)                       |
| Steering doc | `etc/ai/steering/<domain>/<name>.md`                         | `install.sh`; a new domain also needs wiring (see the note below)          |
| Hook         | `etc/ai/hooks/<name>.sh`, then wire it in each tool's config | Nothing to install; scripts are called in place (see `hooks/README.md`)    |
| Persona      | `etc/claude-code/agents/<name>.md` plus registry entries     | `install.sh`, which regenerates personas (see `etc/claude-code/README.md`) |

A new steering domain reaches Claude Code sessions only if it is added to
`UNIVERSAL_STEERING_DOMAINS` (loaded in every session) or `CLAUDE_PATH_SCOPED_STEERING_DOMAINS`
(loaded when a session reads a file matching each doc's `paths:` frontmatter) in
`install/ai-tools.sh`. A path-scoped domain needs `paths:` on every doc, which
`scripts/validate-path-scoped-steering.sh` checks. Otherwise the domain is available only to Kiro
agents (whose JSON lists the domain's glob) and to Claude personas that inline it.
