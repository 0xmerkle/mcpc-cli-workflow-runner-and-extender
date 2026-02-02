---
name: newsletter-repurpose
description: Scrape AITX newsletter, generate X thread and LinkedIn post, write to Notion

inputs:
  --dry-run:
    type: flag
    description: Preview the pipeline without executing

outputs:
  type: object
  schema:
    article:
      type: object
      description: "Scraped article title and text preview"
    social_content:
      type: object
      description: "Generated X thread (array of tweets) and LinkedIn post (text)"
    notion:
      type: object
      description: "Notion write status, page ID, and page URL"

requires:
  - apify
  - notion

servers:
  apify:
    port: 8083
    tools:
      - call-actor
      - get-actor-run
      - get-actor-output
  notion:
    port: 8087
    tools:
      - notion-create-pages

actor: apify/website-content-crawler
notion_parent_page_id: 2fb7c41c95b080999f32fbf2c3bf90ab

estimated_cost: "$0.05"
estimated_time: "60-120 seconds"
verified: true
---

## What It Does

1. Scrapes the AITX Community newsletter archive page (https://aitx.beehiiv.com/archive)
2. Extracts the most recent post URL from the archive
3. Scrapes the full article content from that post
4. Generates social content:
   - X thread (3-5 tweets, summary style, no hashtags)
   - LinkedIn post (professional summary, no hashtags)
5. Creates a new Notion page under the "AITX Community Weekly Repurposed Content" parent page
6. Writes the social content to the Notion page with formatted blocks

## Usage

```bash
# Dry run (preview what would happen)
bash .claude/workflows/newsletter-repurpose/run.sh --dry-run

# Live run
bash .claude/workflows/newsletter-repurpose/run.sh
```

No positional arguments needed -- the workflow always scrapes the most recent newsletter.

## Output

Structured JSON to stdout with:
- `article` - title and text preview of the scraped newsletter
- `social_content.x_thread` - array of tweet objects
- `social_content.linkedin_post` - full LinkedIn post text
- `notion.status` - "complete", "page_created_content_failed", or "failed"
- `notion.page_url` - URL to the created Notion page

## Error Handling

- Archive scrape failure: STOP, report error
- No post URL found: STOP, report with archive text preview
- Article scrape failure: STOP, report error
- Notion page creation failure: Print content to stdout as fallback
- Notion content append failure: Report warning, page still exists

## Prerequisites

- Apify MCP proxy on port 8083 (authenticated)
- Notion MCP proxy on port 8087 (authenticated, with access to parent page)
