# AI Prompt Management

This directory contains reusable prompts for AI chat sessions. The prompt management system provides
shell functions to easily save, organize, and reuse common prompts across any AI service (Amazon Q,
Claude, ChatGPT, Gemini, etc.).

## Setup

The commands below are subcommands of one `ai-prompt` shell function, defined in
`scripts/ai-prompt.sh`. `etc/zsh/init.zsh` sources it and adds its tab completion, so add this line
to your interactive zsh config (the dotfiles repo does this from `conf.d/ai-dotfiles.zsh`):

```zsh
source "${AI_DOTFILES_DIR:-$HOME/.ai-dotfiles}/etc/zsh/init.zsh"
```

Prompts are read from and written to `${AI_DOTFILES_DIR:-$HOME/.ai-dotfiles}/etc/ai/prompts`.

## Available Commands

- `ai-prompt save <name>` (`s`) - Save a new prompt (will prompt for input)
- `ai-prompt use <name>` (`u`) - Copy prompt to clipboard
- `ai-prompt list` (`ls`, `l`) - List all available prompts
- `ai-prompt show <name>` (`cat`) - Display a prompt
- `ai-prompt edit <name>` (`e`) - Edit a prompt in your default editor
- `ai-prompt delete <name>` (`rm`, `d`) - Delete a prompt
- `ai-prompt help` (`h`) - Show help message

## Usage Examples

### Save a new prompt

```bash
ai-prompt save debugging-python
# Then paste your prompt and press Ctrl+D
```

### Use an existing prompt

```bash
ai-prompt use code-review
# Prompt is copied to clipboard, ready to paste into any AI chat
```

### List available prompts

```bash
ai-prompt list
```

### Edit a prompt

```bash
ai-prompt edit code-review
```

## Organization

Prompts are stored as Markdown files (`<name>.md`) in this directory. You can organize them by:

- Creating descriptive names (e.g., `code-review-security`, `documentation-api`)
- Using prefixes for categories (e.g., `debug-`, `review-`, `doc-`)
- Keeping them focused on specific use cases

## AI Service Compatibility

These prompts work with any AI chat service:

- **Amazon Q** - For coding and AWS-related tasks
- **Claude** - For writing, analysis, and general assistance
- **ChatGPT** - For brainstorming and problem-solving
- **Gemini** - For research and creative tasks
- **GitHub Copilot Chat** - For code-specific assistance
- **Any other AI chat service**

## Best Practices

1. **Be specific** - Create prompts for specific scenarios rather than generic ones
1. **Include context** - Add instructions about what type of code or information to include
1. **Use templates** - Include placeholders like `[CODE HERE]` or `[DESCRIPTION]` where appropriate
1. **Version control** - These prompts are tracked in git, so you can version and share
   them
1. **Test prompts** - Try your prompts with different AI services to ensure they produce good
   results
1. **Cross-platform** - Design prompts that work well across different AI services
1. **Follow dependencies** - Always run prerequisite analyses before dependent ones (see Dependency
   Hierarchy below)
1. **Use main branch** - Most analysis prompts require running from `main` or `master` branch for
   accurate results

## Analysis Groups

The analysis prompts serve two distinct purposes:

**Core analyses** build cross-repo understanding — what a project does, how it's built, what data it
uses, and how it integrates with other systems. Run these on any repo you want to understand,
especially repos you don't actively develop in. These feed into knowledge bases for cross-platform
troubleshooting and architectural questions.

| Analysis     | Purpose                                       |
| ------------ | --------------------------------------------- |
| project      | What the repo does and its current state      |
| architecture | System design, components, and tech stack     |
| schema       | Data models, database schemas, API structures |
| integration  | External APIs, services, and data flows       |

**Deep analyses** are inward-facing — they help you improve a repo you're actively working in. Run
these selectively on your primary development repositories when you need targeted insight.

| Analysis       | Purpose                                    |
| -------------- | ------------------------------------------ |
| documentation  | Documentation quality and completeness     |
| testing        | Test strategy, coverage, and gaps          |
| technical-debt | Code quality issues and refactoring needs  |
| performance    | Bottlenecks and optimization opportunities |
| security       | Security posture and vulnerabilities       |

Use `run-core-analyses` for the core set or `run-all-analyses` for the full suite.

## Prompt Dependencies

Many analysis prompts have prerequisite requirements and must be run in a specific order. Each
prompt checks for required analysis files and will abort if prerequisites are missing.

### Dependency Hierarchy

```text
Level 0 (No Dependencies - Can run anytime):
├── project-analysis          # Foundation for all other analyses
├── branch-analysis           # Git branch and commit analysis
├── branch-inventory          # All-branch inventory and triage
├── discover-previous-work    # Understand current implementation state
├── docs-audit                # Check markdown docs are reachable, complete, accurate, and useful
├── ai-tool-best-practices    # Compare one AI tool's config against current best practices
├── ai-tool-parity-audit      # Check permission/security parity across AI tools
├── git-config-audit          # Audit etc/git/ for newer git features (dotfiles repo)
├── pr-description           # Generate pull request descriptions
├── refactor-plan            # Create refactoring plans
├── run-all-analyses         # Orchestrate all 9 analyses in dependency order
├── run-core-analyses        # Orchestrate core 4 analyses (P/A/S/I)
├── agent-harness-audit      # Map this repo as an agent harness and find gaps
├── claude-code-analysis     # Research Claude Code releases and evaluate config updates
├── commit-analysis          # Analyze commit history patterns and quality
├── component-compatibility-review # Review hardware component compatibility
├── docs-review              # Review documentation repository structure and quality
├── kiro-analysis            # Research Kiro CLI releases and evaluate config updates
├── shared-placement-audit   # Audit skills and steering placement (read-only)
├── steering-gap-analysis    # Analyze kiro-cli agent steering docs for gaps
├── steering-vs-skill-review # Evaluate steering doc placement vs skill conversion
├── summarize-jira-ticket    # Fetch and summarize JIRA tickets
├── zunit-pre-push-audit     # Audit the zunit pre-push tests in the dotfiles repo
├── vim-native-coverage-audit # Audit ~/.dotfiles Vim plugins for stock-Vim coverage
├── vim-practice-session     # Interactive vim skills practice
└── zsh-best-practices        # Compare zsh/Zephyr config against current best practices

Level 1 (Requires: project-analysis):
├── architecture-analysis     # System design and architecture
├── schema-analysis          # Database schemas and data models
└── documentation-analysis    # Documentation quality and completeness

Level 2 (Requires: project + architecture; integration also requires schema):
├── integration-analysis      # External APIs, databases, services
├── testing-analysis         # Testing strategy and coverage
└── technical-debt-analysis  # Code quality and refactoring opportunities

Level 3 (Requires: architecture-analysis + integration-analysis):
└── performance-analysis     # Performance bottlenecks and optimization

Level 4 (Requires: project-analysis + architecture-analysis + integration-analysis):
└── security-analysis        # Security posture and vulnerabilities
```

### Execution Order

For comprehensive project analysis, run prompts in this order:

1. **Start Here**: `project-analysis` (required by most other analyses)
1. **Level 1 Group** (can run in any order):
   - `architecture-analysis` (required by technical analyses)
   - `schema-analysis` (required by integration analysis)
   - `documentation-analysis`
1. **Level 2 Group** (can run in any order):
   - `integration-analysis` (required for performance and security)
   - `testing-analysis`
   - `technical-debt-analysis`
1. **Advanced Analyses**:
   - `performance-analysis` (requires integration-analysis)
   - `security-analysis` (requires project + architecture + integration)

### Independent Prompts

These prompts can be run at any time without prerequisites:

- `branch-analysis` - Analyze current git branch changes
- `agent-harness-audit` - Map this repo as an agent harness and find gaps
- `ai-tool-best-practices` - Research best practices for one AI tool and compare against local config
- `ai-tool-parity-audit` - Audit permission and security parity across the AI tool configs
- `branch-inventory` - Inventory all local branches with maturity and triage recommendations
- `claude-code-analysis` - Research Claude Code releases and evaluate config updates
- `commit-analysis` - Analyze commit history patterns and quality
- `component-compatibility-review` - Review hardware component compatibility
- `discover-previous-work` - Understand work-in-progress state
- `docs-audit` - Check markdown docs are reachable, complete, accurate, and useful
- `docs-review` - Review documentation repository structure and quality
- `git-config-audit` - Audit `etc/git/` for newer git features (run from the dotfiles repo)
- `kiro-analysis` - Research Kiro CLI releases and evaluate config updates
- `pr-description` - Generate pull request descriptions
- `refactor-plan` - Create refactoring strategies
- `run-all-analyses` - Run all 9 analysis prompts in dependency order (orchestrator)
- `run-core-analyses` - Run core 4 analyses: project, architecture, schema, integration
- `shared-placement-audit` - Audit skills and steering placement in `shared/` (read-only)
- `steering-gap-analysis` - Analyze kiro-cli agent steering docs for gaps
- `steering-vs-skill-review` - Evaluate steering doc placement vs skill conversion
- `summarize-jira-ticket` - Fetch and summarize JIRA tickets
- `vim-native-coverage-audit` - Audit ~/.dotfiles Vim plugins for stock-Vim coverage
- `vim-practice-session` - Practice vim skills
- `zsh-best-practices` - Research zsh/Zephyr best practices and compare against local config
- `zunit-pre-push-audit` - Audit the zunit pre-push tests in the dotfiles repo

## Example Prompts

### Development Analysis

- `project-analysis` - **[FOUNDATION]** Comprehensive project overview and current state (outputs to
  `analysis/project-analysis.md`)
- `architecture-analysis` - Technical architecture and system design analysis (outputs to
  `analysis/architecture-analysis.md`)
- `schema-analysis` - Database schemas, data models, and API structures (outputs to
  `analysis/schema-analysis.md`)
- `integration-analysis` - External integrations, APIs, and data flows (outputs to
  `analysis/integration-analysis.md`)
- `security-analysis` - Security posture, vulnerabilities, and compliance (outputs to
  `analysis/security-analysis.md`)
- `performance-analysis` - Performance characteristics, bottlenecks, and optimization (outputs to
  `analysis/performance-analysis.md`)
- `testing-analysis` - Testing strategy, coverage, and quality assurance (outputs to
  `analysis/testing-analysis.md`)
- `documentation-analysis` - Documentation quality, completeness, and maintenance (outputs to
  `analysis/documentation-analysis.md`)
- `technical-debt-analysis` - Code quality issues and refactoring opportunities (outputs to
  `analysis/technical-debt-analysis.md`)

### Git and Code Review

- `branch-analysis` - Analyze git branch differences and changes
- `branch-inventory` - Inventory all local branches with maturity assessment and triage
  recommendations
- `discover-previous-work` - Analyze previous work and determine next steps
- `pr-description` - Generate pull request descriptions
- `refactor-plan` - Create comprehensive refactoring plans (outputs to markdown file)

### Orchestration

- `run-all-analyses` - Run all 9 analysis prompts in dependency order, skipping analyses that are
  already current (compares HEAD commit in metadata vs current HEAD)
- `run-core-analyses` - Run the 4 core analyses (project, architecture, schema, integration) for
  cross-repo understanding

### Configuration and Tooling

- `agent-harness-audit` - Map this repo as an agent harness and find gaps
- `ai-tool-best-practices` - Research best practices for one AI tool and compare against local config
  (outputs to `analysis/<tool>-best-practices-audit.md`)
- `ai-tool-parity-audit` - Audit permission and security parity across tools (outputs to
  `analysis/ai-tool-parity-audit.md`)
- `claude-code-analysis` - Research recent Claude Code releases and evaluate configuration updates
- `component-compatibility-review` - Review hardware component compatibility and specifications
- `docs-review` - Review documentation repository using the docs-review skill workflow
- `kiro-analysis` - Research recent Kiro CLI releases and evaluate configuration updates
- `shared-placement-audit` - Audit which skills and steering docs belong in `shared/` versus their
  own domain (read-only; moves nothing)
- `steering-gap-analysis` - Analyze kiro-cli agent steering docs for missing conventions
- `steering-vs-skill-review` - Evaluate whether steering docs are correctly placed or should be
  skills

### JIRA

- `summarize-jira-ticket` - Fetch and summarize a JIRA ticket with comments and linked issues

### Git and Commit Analysis

- `commit-analysis` - Analyze commit history patterns and quality

### Dotfiles Audits

- `git-config-audit` - Audit `etc/git/` for git features introduced since the last audit (run from
  the dotfiles repo)
- `vim-native-coverage-audit` - Audit the ~/.dotfiles Vim plugin list for drop candidates that stock
  Vim now implements natively (run from the dotfiles repo)
- `zunit-pre-push-audit` - Audit the zunit pre-push tests in the dotfiles repo
- `zsh-best-practices` - Research zsh/Zephyr best practices and compare against the local zsh config
  (outputs to `analysis/zsh-best-practices-audit.md`)

### Documentation Audits

- `docs-audit` - Audit markdown docs at repo and subfolder level for reachability, missing docs,
  accuracy, and usefulness (outputs to `analysis/docs-audit.md`)

### Vim Practice

- `vim-practice-session` - Interactive vim skills practice with progress tracking
