# MCP Workflow Automation for Claude Code

A self-extending automation system that lets Claude Code run web scraping workflows and create new ones on demand.

**What it does:**
- Run pre-built research workflows (Reddit, Twitter, Google) in seconds
- Create custom workflows via natural language conversation
- Handle MCP authentication and session recovery automatically
- Maintain security by requiring human approval for generated code

---

## Quick Start

### Prerequisites

1. Install mcpc CLI:
```bash
npm install -g @apify/mcpc
```

2. Authenticate with Apify:
```bash
mcpc https://mcp.apify.com login
mcpc https://mcp.apify.com connect @apify
```

3. (Optional) Authenticate with Notion:
```bash
mcpc https://mcp.notion.com/mcp login
mcpc https://mcp.notion.com/mcp connect @notion
```

### Installation

Copy the `.claude/` directory to your Claude Code project:
```bash
cp -r /path/to/this-repo/.claude ~/your-project/
chmod +x .claude/workflows/*/run.sh
```

---

## Usage

### Running an Existing Workflow

**Option A: Ask Claude naturally**
```
Research "AI agent frameworks" and summarize what you find
```
Claude will use the `apify-research` workflow automatically.

**Option B: Run directly**
```bash
# Preview what will happen
bash .claude/workflows/apify-research/run.sh "AI agent frameworks" --dry-run

# Run for real
bash .claude/workflows/apify-research/run.sh "AI agent frameworks"
```

**Available workflows:**
| Workflow | What it does | Command |
|----------|--------------|---------|
| `apify-research` | Scrapes Reddit, Twitter, Google for any topic | `bash .claude/workflows/apify-research/run.sh "topic"` |
| `newsletter-repurpose` | Scrapes AITX newsletter, generates social posts, saves to Notion | `bash .claude/workflows/newsletter-repurpose/run.sh` |

---

### Creating a New Workflow

Just describe what you want:
```
Create a workflow to monitor Hacker News for mentions of "OpenClaw"
```

**What happens:**

1. **Interview phase** - Claude asks 5-10 clarifying questions:
   - What triggers this? (manual, scheduled)
   - Where should results go? (stdout, Notion, Slack)
   - What if a source fails? (partial results or fail completely)
   - Cost sensitivity?

2. **Spec generation** - Claude writes a detailed spec to `.claude/tmp/workflow-spec-{name}.md`

3. **Script generation** - Claude generates a bash script to `.claude/candidates/{name}/run.sh`

4. **Review** - Claude shows you the full script and waits for approval

5. **Testing** - You approve, Claude runs a dry-run then a live test

6. **Promotion** - If tests pass, Claude asks to promote to `.claude/workflows/`

After promotion, your workflow is available like any other:
```bash
bash .claude/workflows/hn-monitor/run.sh "OpenClaw"
```

---

## How It Works

### Two-Agent Architecture

| Agent | Role | When to use |
|-------|------|-------------|
| **Orchestrator** | Runs existing workflows, chains outputs, handles errors | "Research X", "Run the newsletter workflow" |
| **Workflow Builder** | Creates new workflows from templates | "Create a workflow to..." |

Claude automatically delegates to the right agent based on your request.

### Security Model

1. **Generated code goes to `candidates/` first** - never directly to `workflows/`
2. **You review the full script** before any execution
3. **Promotion requires explicit approval** after successful test
4. **MCP credentials are sandboxed** - AI-generated scripts access MCP via localhost proxies, never seeing OAuth tokens directly

### Directory Structure
```
.claude/
├── workflows/          # Verified, ready-to-run workflows
├── candidates/         # Unverified workflows awaiting approval
├── agents/             # Orchestrator and workflow-builder instructions
├── skills/             # Reference docs (mcpc CLI, interview process)
├── templates/          # Boilerplate for new workflows
├── common/             # Shared bash utilities
├── config/             # MCP proxy mappings, workflow settings
├── errors/             # Error reports from failed runs
└── tmp/                # Temporary files (specs, test outputs)
```

---

## Workflow Output Format

All workflows output JSON to stdout with a consistent structure:
```json
{
  "workflow": "workflow-name",
  "timestamp": "2026-02-02T12:00:00Z",
  "results": { ... }
}
```

Logs go to stderr, so you can capture just the data:
```bash
bash .claude/workflows/apify-research/run.sh "topic" > results.json
```

---

## Troubleshooting

### MCP Connection Issues

**"OAuth token expired" or "session invalid"**

The system auto-recovers, but if it fails:
```bash
mcpc @apify close
mcpc https://mcp.apify.com login
mcpc https://mcp.apify.com connect @apify
```

### Actor Timeouts

If a workflow times out mid-run, check the tracker file:
```bash
cat /tmp/apify-research-runs.json
```

Then poll for results manually:
```bash
mcpc @apify tools-call get-actor-run runId:="<runId>"
mcpc @apify tools-call get-actor-output datasetId:="<datasetId>" limit:=20
```

### Workflow Not Executable
```bash
chmod +x .claude/workflows/workflow-name/run.sh
```

---

## Configuration

### Workflow Preferences

Edit `.claude/config/workflow-preferences.json` to customize defaults:
```json
{
  "apify-research": {
    "platforms": ["reddit", "twitter", "google"],
    "reddit": { "maxItems": 10 },
    "twitter": { "maxItems": 20 }
  }
}
```

### MCP Proxy Ports

Managed automatically in `.claude/config/mcpc-proxies.json`. Don't edit manually unless troubleshooting.

---

## Costs

Apify actors are pay-per-use:
- **Reddit Scraper Lite**: ~$0.02/run + $0.004/result
- **Twitter Scraper**: Free tier available
- **Google Search Scraper**: ~$0.002/run + $0.005/page
- **Website Content Crawler**: ~$0.03/run + $0.001/page

Typical research query: **< $0.10**

---

## Contributing

### Adding a Workflow

1. Create it using the workflow-builder (natural language)
2. Test thoroughly
3. Submit PR with `workflows/{name}/WORKFLOW.md` and `workflows/{name}/run.sh`

### Reporting Issues

Include:
- Full error output
- `mcpc` session status
- Steps to reproduce

---

## Credits

- Inspired by [mvanhorn's viral Claude Code skill](https://x.com/mvanhorn/status/2015551849710190697)
- Built with [mcpc CLI](https://github.com/apify/mcp-cli) by Apify
- Powered by [Apify Platform](https://apify.com) for web scraping