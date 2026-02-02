# MCP Quick Reference for Workflows

Quick patterns for common MCP operations. For detailed troubleshooting, see `mcp-troubleshooting.md`.

---

## mcpc Output Modes

**Always use `--json` for scripting:**
```bash
# Correct - machine-parseable
response=$(mcpc --json @apify tools-call search-actors keywords:="test")

# Wrong - markdown format, can't parse reliably
response=$(mcpc @apify tools-call search-actors keywords:="test")
```

---

## MCP Response Structure (Per Spec)

Per the [MCP specification](https://modelcontextprotocol.io/specification/2025-06-18/server/tools), well-behaved servers return data in **both** places:

```json
{
  "content": [{"type": "text", "text": "{\"runId\": \"abc\", ...}"}],
  "structuredContent": {"runId": "abc", "status": "SUCCEEDED"}
}
```

- `structuredContent` - parsed JSON object (check first)
- `content[0].text` - serialized JSON string (fallback)

**Note:** Some servers may only populate one or the other. Always try both.

---

## Extraction Patterns

**Using mcpc_extract helper (recommended):**
```bash
source "$CLAUDE_DIR/common/mcpc-sandbox.sh"

run_id=$(echo "$response" | mcpc_extract '.runId')
status=$(echo "$response" | mcpc_extract '.status')
dataset_id=$(echo "$response" | mcpc_extract '.defaultDatasetId')
```

**Manual extraction with fallback:**
```bash
# Try structuredContent first
value=$(echo "$response" | jq -r '.structuredContent.field // empty')

# Fall back to content[0].text if empty
if [ -z "$value" ] || [ "$value" = "null" ]; then
  value=$(echo "$response" | jq -r '.content[0].text | fromjson | .field // empty')
fi
```

---

## Terminal Status Check

Don't just check if status changed - check for terminal states:

```bash
# Using helper
if mcpc_is_terminal "$status"; then
  echo "Actor finished with status: $status"
fi

# Manual check
case "$status" in
  SUCCEEDED|FAILED|ABORTED|TIMED-OUT|TIMEOUT)
    echo "Terminal state reached"
    ;;
  *)
    echo "Still running..."
    ;;
esac
```

---

## Safe Data Handling

**Never use eval with external data:**
```bash
# DANGEROUS - breaks on parentheses, quotes, $, etc.
eval "data_${name}='$(echo "$json" | jq -c .)'"

# SAFE - use temp files
echo "$json" > "$TEMP_DIR/data_${name}.json"
```

**Assemble JSON with jq:**
```bash
jq -n \
  --slurpfile data1 "$TEMP_DIR/part1.json" \
  --slurpfile data2 "$TEMP_DIR/part2.json" \
  '{combined: {first: $data1[0], second: $data2[0]}}'
```

---

## Tool Schema Discovery

Before calling an unfamiliar tool:
```bash
# List all tools
mcpc --json @session tools-list | jq '.tools[].name'

# Get specific tool schema
mcpc @session tools-get tool-name
```

---

## Empty Data Recovery

If workflow returns empty arrays but has dataset IDs:
```bash
if [ "$(echo "$data" | jq 'length')" = "0" ] && [ -n "$dataset_id" ]; then
  # Fallback: fetch from dataset directly
  result=$(mcpc_call --json @apify tools-call get-dataset-items datasetId:="$dataset_id")
  data=$(echo "$result" | mcpc_extract '.items')
fi
```

---

## Async Actor Pattern

```bash
# 1. Start async
response=$(mcpc_call --json @apify tools-call call-actor \
  actor:="actor-id" \
  input:="{...}" \
  async:=true)

run_id=$(echo "$response" | mcpc_extract '.runId')

# 2. Poll for completion
while true; do
  status_response=$(mcpc_call --json @apify tools-call get-actor-run runId:="$run_id")
  status=$(echo "$status_response" | mcpc_extract '.status')
  
  if mcpc_is_terminal "$status"; then
    dataset_id=$(echo "$status_response" | mcpc_extract '.defaultDatasetId')
    break
  fi
  
  sleep 5
done

# 3. Fetch results
if [ "$status" = "SUCCEEDED" ]; then
  results=$(mcpc_call --json @apify tools-call get-actor-output datasetId:="$dataset_id")
  items=$(echo "$results" | mcpc_extract '.items')
fi
```

---

## Common Gotchas

| Issue | Cause | Fix |
|-------|-------|-----|
| jq parse error | Missing `--json` flag | Always use `mcpc --json` |
| Empty extraction | Wrong JSON path | Try both structuredContent and content[0].text |
| Polling never exits | Not checking terminal states | Use `mcpc_is_terminal` |
| Script syntax error | eval with special chars | Use temp files + jq |
| "Unrecognized key" | Wrong parameter name | Fetch tool schema first |

---

## Large Response Handling

Write large or user-generated data to temp files:

```bash
TEMP_DIR=$(mktemp -d)
trap "rm -rf '$TEMP_DIR'" EXIT

mcpc_call --json @apify tools-call get-actor-output datasetId:="$id" > "$TEMP_DIR/data.json" 2>/dev/null
items=$(jq '.structuredContent.items // []' "$TEMP_DIR/data.json")
```

| Response Type | Variable OK? | Temp File? |
|---------------|--------------|------------|
| `get-actor-run` | Yes | Not needed |
| `tools-list` | Yes | Not needed |
| `get-actor-output` | No | Required |
| `get-dataset-items` | No | Required |
| `resources-read` (external) | No | Required |