---
name: apify-research
description: Search Reddit, Twitter, and Google for any topic

inputs:
  topic:
    type: string
    required: true
    description: The search term
  platforms:
    type: array
    default: [reddit, twitter, google]
    description: Which platforms to search
  --dry-run:
    type: flag
    description: Preview without executing

outputs:
  type: object
  schema:
    reddit: { type: array, description: "Reddit posts" }
    twitter: { type: array, description: "Tweets" }
    google: { type: array, description: "Search results" }

requires:
  - apify

estimated_cost: "$0.05-0.15"
estimated_time: "30-90 seconds"
verified: true
---

# Apify Research Workflow

Automates research across multiple platforms using Apify actors called via mcpc CLI.

## How to Use
```bash
bash .claude/workflows/apify-research/run.sh "your topic"
bash .claude/workflows/apify-research/run.sh "your topic" --dry-run
```

The script returns raw JSON with results from all three platforms.

## What This Does

Runs three Apify actors in parallel to gather data:
- **Reddit Scraper Lite**: Top posts from Reddit
- **Twitter Scraper**: Latest tweets
- **Google Search Scraper**: Organic search results

## Handling MCP Timeouts

If the MCP CLI times out during execution, the script saves run tracking info to `/tmp/apify-research-runs.json`.

**To recover results from timed-out runs:**

1. Check the tracker file:
```bash
cat /tmp/apify-research-runs.json
```

2. For each run, check if it completed:
```bash
mcpc @apify tools-call get-actor-run runId:="<runId>"
```

3. If status is "SUCCEEDED", fetch the results:
```bash
mcpc @apify tools-call get-actor-output datasetId:="<datasetId>" limit:=20
```

## Actor Details

### Reddit Scraper Lite (`trudax/reddit-scraper-lite`)
- Requires proxy configuration (residential proxies)
- Returns posts with title, url, upvotes, comments count

### Twitter Scraper (`apidojo/tweet-scraper`)
- Fast and reliable
- Returns tweets with text, author, engagement metrics

### Google Search Scraper (`apify/google-search-scraper`)
- Returns organic results with title, url, description
- Max 10 results per page (Google limitation)

## Output Format
```json
{
  "topic": "search term",
  "reddit": { "status": "SUCCEEDED", "data": [...] },
  "twitter": { "status": "SUCCEEDED", "data": [...] },
  "google": { "status": "SUCCEEDED", "data": [...] }
}
```

## Common Issues

**"Request timed out" errors**: Actors are still running in Apify. Check `/tmp/apify-research-runs.json` and poll for results using the recovery commands above.

**Reddit "must rent paid Actor"**: Free trial expired. Either use a paid Apify plan or skip Reddit results.

**Empty Google results**: Google returns complex nested JSON. Extract `organicResults` array from the response.
