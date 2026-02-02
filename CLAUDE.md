# MCP Workflow Automation System

This project enables Claude Code to run and create MCP-powered automation workflows.

---

## What You Have

### 1. Verified Workflows (Ready to Run)
Location: `.claude/workflows/`

These are tested, working automation scripts. **Run them directly:**
```bash
bash .claude/workflows/apify-research/run.sh "AI agents" --dry-run
```

Current workflows:
- `apify-research` - Scrapes Reddit, Twitter, Google for any topic

To see what a workflow does, read its `WORKFLOW.md` file.

### 2. Sub-Agents (Delegate to These)
Location: `.claude/agents/`

| Agent | When to Use | What It Does |
|-------|-------------|--------------|
| `orchestrator` | User wants to run a research task or automation | Runs workflows, handles errors, chains outputs |
| `workflow-builder` | User wants to create a NEW workflow | Interviews user, generates script, manages approval |

**How to delegate:** Read the agent's `.md` file and follow its instructions.

### 3. Skills (For Specific Tasks)
Location: `.claude/skills/`

| Skill | Command | Purpose |
|-------|---------|---------|
| `mcpc` | (reference only) | mcpc CLI documentation - read when debugging MCP issues |
| `workflow-interview` | `/workflow-interview "description"` | Interview user before creating a new workflow |

### 4. Shared Utilities (For Scripts)
Location: `.claude/common/`

| File | Purpose | When Used |
|------|---------|-----------|
| `mcpc-sandbox.sh` | Security layer - routes MCP calls through localhost proxies | **Sourced by every workflow script** |
| `session-recovery.sh` | Auto-recovers expired MCP sessions | When mcpc commands fail with auth errors |
| `retry.sh` | Retry with exponential backoff, circuit breaker | When making flaky API calls |
| `validate-output.sh` | Validates workflow output format | During testing before promotion |
| `mcpc-patterns.md` | Quick reference for mcpc usage patterns | **Read this when debugging MCP issues** |

### 5. Templates (For Workflow Builder Only)
Location: `.claude/templates/`

These are boilerplate scripts that `workflow-builder` uses to generate new workflows. **Do not run these directly.**

### 6. Config Files
Location: `.claude/config/`

| File | Purpose |
|------|---------|
| `mcpc-proxies.json` | Maps MCP servers to localhost ports (security) |
| `workflow-preferences.json` | Per-workflow settings (max items, platforms, etc.) |

---

## Quick Decision Tree

```
User Request
    │
    ├─► "Research [topic]" or "Find info about [X]"
    │   └─► Delegate to orchestrator agent
    │       └─► It will run apify-research workflow
    │
    ├─► "Create a workflow to [do something]"
    │   └─► Delegate to workflow-builder agent
    │       └─► It will use /workflow-interview skill first
    │       └─► Then generate, test, and promote
    │
    ├─► "Run [workflow-name]"
    │   └─► bash .claude/workflows/{name}/run.sh "input"
    │
    └─► Need to call MCP tools directly?
        └─► Read .claude/skills/mcpc/SKILL.md first
```

---

## Rules

### Execution Rules
1. **Only run workflows from `workflows/`** - Never execute from `candidates/` without user approval
2. **Workflow-builder outputs to `candidates/` only** - Never directly to `workflows/`
3. **Promotion requires approval** - Candidate runs successfully → prompt user → move to `workflows/`

### Testing Rules (for workflow-builder)
1. **Dry run first** - Always run with `--dry-run` before live test
2. **Use realistic inputs** - Test with actual use case data, not "test"
3. **Validate output** - Use `validate-output.sh` to check results
4. **All checks must pass** - Exit code 0, valid JSON, no auth errors

### Error Handling
1. If a workflow fails mid-run: **STOP**
2. Report what failed and why
3. Write error report to `.claude/errors/{workflow}-{timestamp}.md`
4. **DO NOT** auto-fix or retry without user consent

### MCP Session Recovery
When ANY mcpc command fails with auth/session errors:
1. Try: `mcpc @session restart`
2. If that fails: `mcpc @session close && mcpc [url] connect @session`
3. Only then report to user if recovery failed

---

## Directory Reference

```
.claude/
├── agents/
│   ├── orchestrator.md        # READ THIS to run workflows
│   └── workflow-builder.md    # READ THIS to create workflows
├── skills/
│   ├── mcpc/SKILL.md          # mcpc CLI reference
│   └── workflow-interview/SKILL.md  # Interview skill for new workflows
├── workflows/                  # VERIFIED - safe to run
│   └── apify-research/
│       ├── WORKFLOW.md        # What it does, inputs/outputs
│       └── run.sh             # The executable script
├── candidates/                 # UNVERIFIED - needs approval
├── templates/                  # FOR WORKFLOW-BUILDER ONLY
├── common/
│   ├── mcpc-sandbox.sh        # Security layer (sourced by scripts)
│   ├── session-recovery.sh    # Auto-recover expired sessions
│   ├── retry.sh               # Retry utilities
│   ├── validate-output.sh     # Output validation for testing
│   └── mcpc-patterns.md       # READ THIS for mcpc debugging
├── config/
│   ├── mcpc-proxies.json      # MCP server → localhost port mapping
│   └── workflow-preferences.json
├── errors/                     # Error reports go here
└── tmp/                        # Scratch space (specs, test outputs)
```

---

## Workflow Lifecycle

```
1. User requests new workflow
         │
         ▼
2. /workflow-interview gathers requirements
         │
         ▼
3. Spec written to .claude/tmp/workflow-spec-{name}.md
         │
         ▼
4. workflow-builder generates script to candidates/
         │
         ▼
5. User reviews full script
         │
         ▼
6. Test: dry-run → live test → validate output
         │
         ▼
7. All tests pass? → Prompt for promotion
         │
         ▼
8. mv candidates/{name} → workflows/{name}
         │
         ▼
9. Workflow now available for orchestrator
```

---

## MCP Setup (For Users)

```bash
npm install -g @apify/mcpc
mcpc https://mcp.apify.com login
mcpc https://mcp.apify.com connect @apify
```

---

## Maintenance

### Cleaning Up Old Candidates

Candidates that were never promoted may accumulate:

```bash
# Find candidates older than 30 days
find .claude/candidates -name "WORKFLOW.md" -mtime +30
```

Before deleting, ask the user if they want to keep or remove each one.

### Demoting Broken Workflows

If a verified workflow starts failing:

```bash
mv .claude/workflows/{name} .claude/candidates/{name}
chmod -x .claude/candidates/{name}/run.sh
```

Then update `WORKFLOW.md` to set `verified: false`.

---

## Stay on Task

When given a task, do ONLY what the user asked.

**If you discover an unrelated issue:**
1. STOP - Do not act on it
2. REPORT - Briefly describe what you found  
3. ASK - Let the user choose

**DO NOT:**
- Fix unrelated issues without asking
- Refactor code you weren't asked to touch
- Chase interesting problems you discover