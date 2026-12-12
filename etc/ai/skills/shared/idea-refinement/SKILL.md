---
name: idea-refinement
description: Use when deciding what to work on next, scoping or stress-testing an idea, or otherwise in planning/ideation mode (not yet executing an agreed plan) — critically analyze and refine ideas through a lightweight capture-refine-promote funnel using ideas.md, backlog.md, and todo.md. Also use to audit, clean up, or prune those files. Load at the start of planning, before picking an idea to build.
---

# Idea Refinement

## Purpose

A lightweight funnel for moving work from raw thought to committed action, for solo personal
projects. It sits *upstream* of committed work — the point where an idea is critically analyzed,
stress-tested against the project, scoped, and only then promoted toward planned commits.

This is deliberately **not** a Scrum/Jira process. There are no story points, acceptance-criteria
templates, or user-story boilerplate. That overhead earns its place when coordinating a team; for a
solo project it is friction. Keep the funnel prose minimal and the critique substantive.

## The Three Tiers

The funnel has three states, one file each. An item lives in the file matching its tier.

| Tier      | File         | Holds                                                       |
| --------- | ------------ | ----------------------------------------------------------- |
| Capture   | `ideas.md`   | Raw ideas, half-formed thoughts, "might want to do this"    |
| Refined   | `backlog.md` | Ideas that survived stress-testing but aren't sequenced yet |
| Committed | `todo.md`    | Work broken into planned commits, in dependency order       |

- **`ideas.md` holds only unrefined ideas.** Never write refined ideas there.
- **`backlog.md` holds every refined idea.** Create it on the first promotion.
- **`todo.md` is owned by the `todo` skill** and tied to the `commit-workflow` skill. This skill
  feeds it; it does not redefine it.

See `references/ideas-template.md` and `references/backlog-template.md` for file structure.

## When to Engage

Engage this skill when **beginning planning or ideation work** — not when troubleshooting a specific
bug or executing an already-planned commit. Concretely:

- The user asks for ideas, next steps, or "what should I work on."
- The user floats a new feature or expansion idea.
- The user asks to stress-test, scope, or critique an idea.
- `ideas.md` or `backlog.md` exists and the user is reviewing or triaging it.
- A handoff or todo item names an idea as "next work" — being *queued* is not evidence it was
  *refined*. Check its funnel tier (`ideas.md` vs `backlog.md`) before treating it as ready to code;
  if settling its scope surfaces open questions, it belongs back in refinement, not in a commit
  plan.

If `ideas.md`, `backlog.md`, and `todo.md` are auto-loaded into context (they are for the
code/docs/ansible agents), use that content proactively: if the user raises an idea already
captured, say so and pick up where refinement left off rather than starting over.

## Drift Check on Load

When this skill loads, glance at the funnel files already in context for drift signals (listed in
`references/audit.md`). This is a cheap, context-only look: no git history, no extra searching.
Suggest an audit when there is one clear signal (an item in the wrong tier, a dangling `→` pointer,
or work you have seen ship) or two or more minor ones.

- Surface it up front, not buried. Lead with it, or give it its own short paragraph before the body
  of your answer, so a one-line suggestion at the tail of a long response can't be missed. Say it
  once per session, in one or two sentences: name the signals with an example each, and offer the
  audit.
- When the drift signal is itself the honest answer to what the user asked — e.g. they asked what's
  next and `todo.md` is dominated by finished work — the audit *is* the lead recommendation, not a
  footnote under the pick list.
- Carry on with the user's actual request. Never run the audit or edit the files uninvited.

## Picking What's Next

When asked what to work on next, read the funnel files and answer in tier order. This is read-only;
write nothing.

1. **`todo.md`** — open items: an in-flight commit plan first, then unblocked items. List blocked
   items last with their blocker.
1. **`backlog.md`** — refined items under Ready to sequence, each a candidate for a commit plan. An
   item waiting on something names that blocker and is listed after unblocked items.
1. **`ideas.md`** — unrefined ideas, offered as candidates to *refine*, not to build.

Return a short ranked list: tier, item, a one-line reason, and any blocker. Name one top
recommendation. If a tier is empty or its file is missing, say so and move to the next.

If the Drift Check fired this turn (e.g. `todo.md` is full of finished items), surface that audit
suggestion *before* the ranked list, not appended after it.

## Capturing Ideas

When the user floats an idea, append it to the **Unrefined** section of `ideas.md` verbatim enough
to preserve intent. Do not critique at capture time unless asked — capture is cheap and
interruption-free by design.

## Refining Ideas (the core work)

When asked to refine, analyze next steps, or stress-test, work each idea through this critique. Be a
critical partner, not a cheerleader — the value is in finding the weaknesses.

For each idea, produce:

1. **Stress-test against the project.** Does it fit the project's purpose, constraints, and existing
   architecture? What does it conflict with or duplicate? What breaks if it ships?
1. **Scope assessment.** Is the ask too big, too vague, or bundling several changes? Recommend
   splitting, narrowing, or reshaping the ask itself — not just accepting it.
1. **Research flags.** What is unknown and must be settled before committing? Name the specific
   question, not "needs research" in the abstract.
1. **Verdict** — one primary verdict; add a secondary note when an idea genuinely straddles two
   (e.g. "Reshape — also needs research on X before promoting"):
   - **Promote** — survived critique; ready to move to `backlog.md`.
   - **Reshape** — worth doing but not as asked; record the recommended change to scope/approach.
   - **Needs research** — sound but blocked on a named unknown; stays in Unrefined with the question
     recorded.
   - **Drop** — doesn't fit; remove it from the funnel files with no breadcrumb. If the reason is
     worth keeping across sessions, save it to engram, not a funnel file.

Use the output contract in `references/critique-output.md`. Keep each critique tight — a few
sentences per section, not an essay.

## Promotion

- **Unrefined → Refined**: on a `Promote` verdict, move the idea (with its scope decision) from
  `ideas.md` into `backlog.md`, creating the file if it does not exist.
- **Refined → committed** (into the `todo.md` tier): when an item is validated and the user is ready
  to start work on it, load the `commit-workflow` and `todo` skills before recording a plan or
  editing any file (loading this skill does not count). Then break the item into atomic git commits
  in dependency order, present the plan for approval, and record it in `todo.md` (see the `todo`
  skill's template for its structure). This skill's work ends once that plan is recorded in
  `todo.md`; `commit-workflow` governs everything after: editing files, verifying, and the user's
  git commits.

Promotion is a write to git-ignored working files, so it follows the "non-committable work" note in
the `commit-workflow` skill — there is nothing to commit, so say so and move on.

- **The verdict is the user's call, not yours.** Refinement produces a *recommendation* — present
  the critique and proposed verdict, then PAUSE for the user to accept, reject, or adjust before
  writing anything to `ideas.md`/`backlog.md`. Do not critique-and-promote in the same turn (the
  files being git-ignored does not make the promotion yours to decide).
- **Promotion is a MOVE, not a copy.** When an item graduates a tier, DELETE it from the source file
  — leave no breadcrumb comment ("promoted to backlog.md") and no trailing prose behind. Each file
  holds only its current-tier items.

## Detailed Designs

When an item is complex enough to need a worked-out design before it can be broken into commits — a
security fix, a migration, a multi-file refactor — link an implementation guide from the item (see
the `implementation-guide` skill). Reference it as a git-ignored `plan-<slug>.md` in the project
root, e.g. `- Migrate auth to OAuth2 → plan-oauth2-migration.md`.

The guide is a **point-in-time execution snapshot** — the before/after code, exact file paths, and
step order are only true at one moment. It is throwaway and never committed. Durable reasoning (why
the change was made, tradeoffs chosen) belongs in the commit message, not the guide.

**Keep funnel items light; route substance out.** `ideas.md`/`backlog.md`/`todo.md` items are short
lines with short sub-items — a one-line scope decision plus a pointer, never multi-paragraph prose.
When refinement produces substantive reasoning worth keeping, put it in a linked file — a throwaway
`plan-<slug>.md` for an execution snapshot, or an `analysis/<slug>.md` for durable
reasoning/handover context — and leave only a `→ <file>` pointer on the item. The trigger: if an
item grows past ~one line plus a few short sub-items, that is the signal to spin the detail out, not
to keep writing. Valuable substance is not the problem — putting it inline in the tracker is.

Most items do not need a guide. Reach for one only when the design is non-obvious enough that
working it out separately de-risks the commit breakdown.

## Tier Transitions

Recommend moving work forward based on **behavioral signals, not line counts**. Never nag about size
thresholds.

- **Consolidate `backlog.md` → `todo.md`** when there is *downstream demand*: `todo.md` is empty or
  nearly done and `backlog.md` holds validated items ready to sequence. The trigger is pull (ready
  for more committed work), not backlog scarcity. Recommend promoting the top items into a commit
  plan.
- **Sequence deadline-driven work by its prerequisites, not the deadline.** An item with an EOL or
  expiry is ready once its prerequisites land; don't park it near the date, because the buffer
  absorbs surprises and busy stretches.

Surface this as a recommendation for the user to accept, not an automatic restructure.

## Auditing the Funnel

The funnel files drift: items finish, ideas get dropped, and open items grow long. Audit when the
user asks to clean up, prune, or audit the working files, or accepts an audit suggested by the drift
check. The signal is behavioral (stale or hard-to-scan items), never file size. Read
`references/audit.md` for the drift signals and the evidence-first workflow, which covers
`ideas.md`, `backlog.md`, `todo.md`, and the `plan-*.md` / `analysis/` files they link.

## What This Skill Does Not Do

- It does not commit anything (working files are git-ignored).
- It does not redefine `todo.md` — that is the `todo` skill's role.
- It does not import Scrum/Jira structure, story templates, or estimation.
