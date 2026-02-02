#!/bin/bash
# Workflow: newsletter-repurpose
# Purpose: Scrape AITX newsletter, extract content, generate social posts, write to Notion
# Servers: @apify, @notion
# Created: 2026-02-02
# Pipeline: apify (scrape archive + article) -> transform (social content) -> notion (write page)

set -e

# === Sandbox Setup ===
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$CLAUDE_DIR/common/mcpc-sandbox.sh"

# === Temp Directory with Cleanup ===
TEMP_DIR=$(mktemp -d)
trap "rm -rf '$TEMP_DIR'" EXIT

# === Configuration ===
CONFIG_FILE="$CLAUDE_DIR/config/workflow-preferences.json"
WORKFLOW_KEY="newsletter-repurpose"
ARCHIVE_URL="https://aitx.beehiiv.com/archive"
NOTION_PARENT_PAGE_ID="2fb7c41c95b080999f32fbf2c3bf90ab"
TIMEOUT=300

load_config() {
  if [ -f "$CONFIG_FILE" ]; then
    jq -r --arg key "$WORKFLOW_KEY" '.[$key] // {}' "$CONFIG_FILE"
  else
    echo '{}'
  fi
}

CONFIG=$(load_config)

# === Input Validation ===
DRY_RUN=false

while [[ $# -gt 0 ]]; do
  case $1 in
    --dry-run) DRY_RUN=true; shift ;;
    -*) echo "Unknown option: $1" >&2; exit 1 ;;
    *) shift ;; # No positional args needed; always scrapes most recent
  esac
done

# === Dry Run ===
if [ "$DRY_RUN" = true ]; then
  cat << 'DRYEOF'
DRY RUN - Would execute:
  Workflow: newsletter-repurpose
  Pipeline:
    1. Fetch sitemap (https://aitx.beehiiv.com/sitemap.xml) to find most recent post
    2. Scrape full article from post URL via @apify
       Actor: apify/website-content-crawler (maxCrawlPages: 1, proxyConfiguration: useApifyProxy)
    4. Generate social content (X thread + LinkedIn post) from article text
    5. Write results to Notion page via @notion
       Parent page: 2fb7c41c95b080999f32fbf2c3bf90ab
  Estimated cost: ~$0.05 (2 small website-content-crawler runs)
  Estimated time: 60-120 seconds
DRYEOF
  exit 0
fi

# Validate all required proxies are available
require_proxies apify notion || exit 1

echo "Starting newsletter-repurpose workflow..." >&2

# === Retry Helper ===
retry_with_backoff() {
  local max_attempts=3
  local delay=2
  local attempt=1
  local result

  while [ $attempt -le $max_attempts ]; do
    if result=$("$@" 2>&1); then
      echo "$result"
      return 0
    fi
    echo "  Attempt $attempt failed, retrying in ${delay}s..." >&2
    sleep $delay
    delay=$((delay * 2))
    attempt=$((attempt + 1))
  done

  echo "ERROR: All $max_attempts attempts failed" >&2
  echo "$result"
  return 1
}

# === Helper: Run actor synchronously with polling ===
run_actor_sync() {
  local actor_id="$1"
  local input_json="$2"
  local label="$3"

  echo "  Starting $label..." >&2

  # Start actor async
  local start_response
  start_response=$(retry_with_backoff mcpc_call --json @apify tools-call call-actor \
    actor:="$actor_id" \
    input:="$input_json" \
    async:=true)

  local run_id
  run_id=$(echo "$start_response" | mcpc_extract '.runId')

  if [ -z "$run_id" ] || [ "$run_id" = "null" ]; then
    echo "ERROR: Failed to start $label - no runId returned" >&2
    echo "$start_response" > "$TEMP_DIR/debug-start-${label}.json"
    return 1
  fi

  echo "    Run ID: $run_id" >&2

  # Poll for completion
  local start_time
  start_time=$(date +%s)

  while true; do
    local elapsed=$(( $(date +%s) - start_time ))
    if [ $elapsed -gt $TIMEOUT ]; then
      echo "ERROR: $label timed out after ${TIMEOUT}s" >&2
      return 1
    fi

    local status_response
    status_response=$(mcpc_call --json @apify tools-call get-actor-run runId:="$run_id" 2>/dev/null || echo '{}')
    local status
    status=$(echo "$status_response" | mcpc_extract '.status')

    if mcpc_is_terminal "$status"; then
      if [ "$status" = "SUCCEEDED" ]; then
        local dataset_id
        dataset_id=$(echo "$status_response" | mcpc_extract '.defaultDatasetId')
        echo "    SUCCEEDED (dataset: $dataset_id)" >&2

        # Fetch results
        mcpc_call --json @apify tools-call get-actor-output \
          datasetId:="$dataset_id" \
          offset:=0 \
          limit:=100 > "$TEMP_DIR/${label}-output.json" 2>/dev/null

        echo "$dataset_id"
        return 0
      else
        echo "ERROR: $label finished with status: $status" >&2
        return 1
      fi
    fi

    echo "    Waiting... (${elapsed}s elapsed)" >&2
    sleep 5
  done
}

# =============================================================================
# STAGE 1+2: Find Most Recent Post URL via Sitemap
# =============================================================================
echo "Stage 1: Fetching sitemap to find most recent post..." >&2

# beehiiv provides a sitemap at /sitemap.xml with all post URLs and lastmod dates
# This is more reliable than scraping the JS-rendered archive page
SITEMAP_URL="https://aitx.beehiiv.com/sitemap.xml"

sitemap_xml=$(curl -sL "$SITEMAP_URL" 2>/dev/null)

if [ -z "$sitemap_xml" ]; then
  echo "ERROR: Failed to fetch sitemap from $SITEMAP_URL" >&2
  exit 1
fi

# Extract post URLs (contain /p/) with their lastmod dates, sort by date, take newest
# Sitemap format: <url><loc>URL</loc><lastmod>DATE</lastmod></url>
# Use grep+sed for portable XML parsing (no xmllint dependency)
post_url=$(echo "$sitemap_xml" \
  | tr '\n' ' ' \
  | sed 's/<url>/\n<url>/g' \
  | grep '/p/' \
  | sed 's/.*<loc>\([^<]*\)<\/loc>.*<lastmod>\([^<]*\)<\/lastmod>.*/\2 \1/' \
  | sort -r \
  | head -1 \
  | awk '{print $2}')

if [ -z "$post_url" ]; then
  echo "ERROR: Could not find any post URLs in sitemap" >&2
  exit 1
fi

echo "  Most recent post URL: $post_url" >&2

# =============================================================================
# STAGE 3: Scrape Full Article
# =============================================================================
echo "Stage 3: Scraping full article..." >&2

article_dataset=$(run_actor_sync \
  "apify/website-content-crawler" \
  "{\"startUrls\":[{\"url\":\"$post_url\"}],\"maxCrawlPages\":1,\"proxyConfiguration\":{\"useApifyProxy\":true}}" \
  "article-scrape")

if [ -z "$article_dataset" ]; then
  echo "ERROR: Article scrape failed" >&2
  exit 1
fi

# Extract article content
article_title=$(jq -r '.structuredContent.items[0].metadata.title // .structuredContent.items[0].title // "Untitled"' "$TEMP_DIR/article-scrape-output.json" 2>/dev/null)
article_text=$(jq -r '.structuredContent.items[0].text // .structuredContent.items[0].markdown // empty' "$TEMP_DIR/article-scrape-output.json" 2>/dev/null)

# Fallback extraction
if [ -z "$article_text" ]; then
  article_text=$(jq -r '.content[0].text' "$TEMP_DIR/article-scrape-output.json" 2>/dev/null | sed -n '/^```json/,/^```$/p' | grep -v '^```' | jq -r '.[0].text // .[0].markdown // empty' 2>/dev/null)
fi
if [ "$article_title" = "null" ] || [ -z "$article_title" ]; then
  article_title=$(jq -r '.content[0].text' "$TEMP_DIR/article-scrape-output.json" 2>/dev/null | sed -n '/^```json/,/^```$/p' | grep -v '^```' | jq -r '.[0].metadata.title // .[0].title // "Untitled"' 2>/dev/null)
fi

if [ -z "$article_text" ]; then
  echo "ERROR: Could not extract article text" >&2
  exit 1
fi

echo "  Article: $article_title" >&2
echo "  Content length: $(echo "$article_text" | wc -c | tr -d ' ') bytes" >&2

# =============================================================================
# STAGE 4: Generate Social Content
# =============================================================================
echo "Stage 4: Generating social content..." >&2

# Extract key content for social posts
# Get first ~300 chars as summary hook, and clean title
clean_title=$(echo "$article_title" | sed 's/[|].*//; s/ - .*//; s/  */ /g' | xargs)
today_date=$(date +%Y-%m-%d)

# Extract the first meaningful paragraph (skip short lines, headers)
first_paragraph=$(echo "$article_text" | tr '\n' ' ' | sed 's/  */ /g' | head -c 600 | sed 's/\.[^.]*$/\./')

# Extract key sentences (first 3 sentences after the opening)
key_points=$(echo "$article_text" | tr '\n' ' ' | sed 's/  */ /g' | grep -oE '[^.!?]+[.!?]' | head -5 | tail -3)

# Build X thread (3-5 tweets, each under 280 chars)
# Store in temp file to avoid quoting issues
jq -n \
  --arg title "$clean_title" \
  --arg url "$post_url" \
  --arg first_para "$first_paragraph" \
  --arg key_points "$key_points" \
  '{
    tweet_1: ("New from the AITX Community newsletter: " + ($title | .[0:220]) + "\n\nHere is what you need to know:"),
    tweet_2: ($first_para | .[0:275]),
    tweet_3: ($key_points | .[0:275]),
    tweet_4: ("Read the full newsletter: " + $url)
  } | to_entries | map({
    index: (.key | ltrimstr("tweet_") | tonumber),
    text: .value
  }) | map(select(.text != null and .text != ""))' > "$TEMP_DIR/x_thread.json"

# Build LinkedIn post (summary style, no hashtags)
jq -n \
  --arg title "$clean_title" \
  --arg url "$post_url" \
  --arg first_para "$first_paragraph" \
  --arg key_points "$key_points" \
  '{
    text: (
      $title + "\n\n" +
      $first_para + "\n\n" +
      $key_points + "\n\n" +
      "Read the full newsletter: " + $url
    )
  }' > "$TEMP_DIR/linkedin_post.json"

x_thread=$(cat "$TEMP_DIR/x_thread.json")
linkedin_post=$(jq -r '.text' "$TEMP_DIR/linkedin_post.json")

echo "  X thread: $(echo "$x_thread" | jq 'length') tweets" >&2
echo "  LinkedIn post: $(echo "$linkedin_post" | wc -c | tr -d ' ') chars" >&2

# =============================================================================
# STAGE 5: Write to Notion
# =============================================================================
echo "Stage 5: Writing to Notion..." >&2

page_title="${clean_title} - Repurposed ${today_date}"

# Build Notion page content as Markdown
# notion-create-pages takes: parent.page_id, pages[].properties.title, pages[].content (Markdown)
# Build the numbered tweet list for Markdown
tweet_list=$(echo "$x_thread" | jq -r 'to_entries | map("\(.key + 1). \(.value.text)") | join("\n")')

# Build full page content as Markdown using jq for safe escaping
page_content=$(jq -n \
  --arg post_url "$post_url" \
  --arg tweet_list "$tweet_list" \
  --arg linkedin "$linkedin_post" \
  '
  "## Source\n" +
  $post_url + "\n\n" +
  "---\n\n" +
  "## X Thread\n" +
  $tweet_list + "\n\n" +
  "---\n\n" +
  "## LinkedIn Post\n" +
  $linkedin
  ' | sed 's/^"//; s/"$//; s/\\n/\n/g')

# Write content to temp file for safe passing
echo "$page_content" > "$TEMP_DIR/notion_content.md"

# Build the pages JSON payload using jq
jq -n \
  --arg page_id "$NOTION_PARENT_PAGE_ID" \
  --arg title "$page_title" \
  --arg content "$page_content" \
  '{
    parent: {page_id: $page_id},
    pages: [{
      properties: {title: $title},
      content: $content
    }]
  }' > "$TEMP_DIR/notion_payload.json"

# Call notion-create-pages with the structured payload
# mcpc expects each top-level key as a separate param
notion_response=$(retry_with_backoff mcpc_call --json @notion tools-call notion-create-pages \
  parent:="{\"page_id\":\"$NOTION_PARENT_PAGE_ID\"}" \
  pages:="[{\"properties\":{\"title\":\"$page_title\"},\"content\":$(jq -Rs '.' "$TEMP_DIR/notion_content.md")}]")

# Extract page info from response
# notion-create-pages returns created page data
new_page_id=$(echo "$notion_response" | mcpc_extract '.results[0].id')
if [ -z "$new_page_id" ] || [ "$new_page_id" = "null" ]; then
  # Fallback: try other response shapes
  new_page_id=$(echo "$notion_response" | mcpc_extract '.id')
fi
if [ -z "$new_page_id" ] || [ "$new_page_id" = "null" ]; then
  new_page_id=$(echo "$notion_response" | jq -r '.structuredContent // .content[0].text // empty' 2>/dev/null | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)
fi

if [ -z "$new_page_id" ] || [ "$new_page_id" = "null" ]; then
  echo "WARNING: Failed to create Notion page. Content saved to stdout as fallback." >&2
  echo "  Notion response:" >&2
  echo "$notion_response" | jq '.' >&2 2>/dev/null || echo "$notion_response" >&2
  NOTION_WRITE_STATUS="failed"
  NOTION_PAGE_URL="n/a"
else
  echo "  Created Notion page: $new_page_id" >&2
  NOTION_WRITE_STATUS="complete"
  page_id_clean=$(echo "$new_page_id" | tr -d '-')
  NOTION_PAGE_URL="https://www.notion.so/${page_id_clean}"
fi

echo "Workflow complete!" >&2

# =============================================================================
# OUTPUT: Structured JSON to stdout
# =============================================================================
jq -n \
  --arg workflow "newsletter-repurpose" \
  --arg timestamp "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg source_url "$ARCHIVE_URL" \
  --arg post_url "$post_url" \
  --arg article_title "$clean_title" \
  --arg article_text "$article_text" \
  --argjson x_thread "$x_thread" \
  --arg linkedin_post "$linkedin_post" \
  --arg notion_status "$NOTION_WRITE_STATUS" \
  --arg notion_page_id "${new_page_id:-null}" \
  --arg notion_page_url "${NOTION_PAGE_URL:-n/a}" \
  '{
    workflow: $workflow,
    timestamp: $timestamp,
    source: {
      archive_url: $source_url,
      post_url: $post_url
    },
    article: {
      title: $article_title,
      text_length: ($article_text | length),
      text_preview: ($article_text | .[0:500])
    },
    social_content: {
      x_thread: $x_thread,
      linkedin_post: $linkedin_post
    },
    notion: {
      status: $notion_status,
      page_id: $notion_page_id,
      page_url: $notion_page_url
    }
  }'
