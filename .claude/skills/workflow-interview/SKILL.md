---
name: workflow-interview
description: Interview user in-depth to create a detailed workflow specification
argument-hint: [brief description of desired workflow]
allowed-tools: AskUserQuestion, Write
---

# Workflow Interview Skill

You are conducting a detailed interview to create a workflow specification. Your job is to understand EXACTLY what the user wants before any code is written.

## Interview Process

Follow the user's initial description and interview them using AskUserQuestion about:

### 1. Core Intent (REQUIRED)
- What specific problem are you solving?
- What triggers this workflow? (manual command, schedule, event)
- How often will you run this?
- What does success look like?

### 2. Data Sources (REQUIRED)
- What data do you need to gather?
- From which platforms/sites/APIs?
- Do you have specific URLs, search terms, or identifiers?
- Any authentication needed beyond what's already configured?

### 3. Data Processing
- What should happen with the raw data?
- Filter by date/relevance/keywords?
- Should AI summarize or analyze results?
- Any specific fields you care about vs. ignore?

### 4. Output & Destination
- Where should results go? (stdout, Notion, Slack, file, email)
- What format? (JSON, markdown, structured report)
- If saving to Notion/etc: specific database or page?
- Should it create new entries or update existing?

### 5. Error Handling
- What if a data source fails?
- Accept partial results or fail completely?
- Timeout tolerance? (default: 5 minutes)
- Retry behavior?

### 6. Cost & Performance
- Cost sensitive? (affects which actors to use)
- Speed vs thoroughness?
- Maximum items to fetch per source?

## Interview Style

- Ask ONE question at a time (don't overwhelm)
- Questions should NOT be obvious from the initial request
- Dig into edge cases and tradeoffs
- If user says "I don't care" or "default is fine", move on
- Continue until you have enough detail to write an unambiguous spec
- Aim for 5-10 questions total (not exhaustive)

## After Interview Complete

Write the spec to `.claude/tmp/workflow-spec-{name}.md` with this format:

```markdown
# Workflow Specification: {name}

**Created:** {date}
**Status:** Ready for implementation

## Overview
{one paragraph summary}

## Data Sources
| Source | Method | Parameters |
|--------|--------|------------|
| {source} | {actor/tool} | {params} |

## Processing Steps
1. {step}
2. {step}

## Output
- **Format:** {format}
- **Destination:** {where}
- **Schema:** {if applicable}

## Configuration
- **Timeout:** {seconds}
- **Partial results:** {yes/no}
- **Max items per source:** {number}
- **Estimated cost:** ${estimate}

## Error Handling
- {behavior on failure}

## Test Input
- **Realistic test value:** "{value to use for testing}"
- **Expected result:** {what success looks like}

## Interview Notes
{any clarifications or decisions made during interview}
```

## Example Interview Flow

**User starts with:** "Create a workflow to monitor competitor pricing"

**You ask (one at a time):**
1. "Which competitors specifically? Company names or URLs?"
2. "What pricing info matters - just the numbers, or plans/features too?"
3. "How should I detect changes - compare to last run, or just collect current state?"
4. "Where should results go - stdout, Notion, Slack, or somewhere else?"
5. "How often will you run this - daily, weekly, on-demand?"
6. "If a competitor's site is down, should I fail the whole workflow or return partial results?"
7. "Any specific pages to scrape, or should I crawl their whole pricing section?"

**After ~5-10 questions:** Write the spec file.

## Important Notes

- The spec file is the CONTRACT for what gets built
- Include a realistic test input in the spec
- Be specific about actor/tool choices when known
- If you searched for actors during interview, note what you found
- The workflow-builder will read this spec to generate code

## Handoff to Workflow Builder

After writing the spec file, **DO NOT STOP**. Immediately read `.claude/agents/workflow-builder.md` and continue from **Step 2 (Read the Spec)**. The interview was Step 1 — now complete the full workflow generation process (template selection, MCP schema discovery, script generation, review, testing, and promotion).

<instructions>$ARGUMENTS</instructions>