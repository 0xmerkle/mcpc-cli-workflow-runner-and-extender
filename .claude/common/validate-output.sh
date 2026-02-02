#!/bin/bash
# Validates workflow output meets basic requirements
# Compatible with bash 3.2+ (macOS default)
#
# USAGE:
#   bash validate-output.sh < output.json
#   cat output.json | bash validate-output.sh
#   echo "$output" | source validate-output.sh && validate_workflow_output
#
# EXIT CODES:
#   0 - Validation passed
#   1 - Validation failed (see stderr for details)

validate_workflow_output() {
  local output=$(cat)
  local error_count=0
  
  echo "Validating workflow output..." >&2
  
  # Check it's valid JSON
  if ! echo "$output" | jq . >/dev/null 2>&1; then
    echo "  ✗ Output is not valid JSON" >&2
    error_count=$((error_count + 1))
    # Can't continue if not valid JSON
    echo "" >&2
    echo "Validation FAILED ($error_count errors)" >&2
    return 1
  fi
  echo "  ✓ Valid JSON" >&2
  
  # Check required fields exist
  if echo "$output" | jq -e '.workflow' >/dev/null 2>&1; then
    echo "  ✓ Has 'workflow' field" >&2
  else
    echo "  ✗ Missing 'workflow' field" >&2
    error_count=$((error_count + 1))
  fi
  
  if echo "$output" | jq -e '.timestamp' >/dev/null 2>&1; then
    echo "  ✓ Has 'timestamp' field" >&2
  else
    echo "  ✗ Missing 'timestamp' field" >&2
    error_count=$((error_count + 1))
  fi
  
  # Check for error indicators in output
  if echo "$output" | jq -e '.error' >/dev/null 2>&1; then
    local err_msg=$(echo "$output" | jq -r '.error')
    echo "  ✗ Output contains error: $err_msg" >&2
    error_count=$((error_count + 1))
  else
    echo "  ✓ No error field present" >&2
  fi
  
  # Check for common failure patterns
  if echo "$output" | grep -qiE '"status":\s*"FAILED"'; then
    echo "  ⚠ Warning: Contains FAILED status (may be partial failure)" >&2
  fi
  
  # Check data isn't completely empty (warning only)
  local has_data=false
  for field in results data platforms items; do
    if echo "$output" | jq -e ".$field | length > 0" >/dev/null 2>&1; then
      has_data=true
      break
    fi
  done
  
  if [ "$has_data" = true ]; then
    echo "  ✓ Contains data" >&2
  else
    echo "  ⚠ Warning: No data found in common fields (results, data, platforms, items)" >&2
  fi
  
  # Report
  echo "" >&2
  if [ $error_count -eq 0 ]; then
    echo "Validation PASSED" >&2
    return 0
  else
    echo "Validation FAILED ($error_count errors)" >&2
    return 1
  fi
}

# Validate test run results (more comprehensive)
# Usage: validate_test_run exit_code stdout_file stderr_file
validate_test_run() {
  local exit_code=$1
  local stdout_file=$2
  local stderr_file=$3
  local error_count=0
  
  echo "Validating test run..." >&2
  echo "" >&2
  
  # Check exit code
  if [ "$exit_code" -eq 0 ]; then
    echo "  ✓ Exit code: 0" >&2
  else
    echo "  ✗ Exit code: $exit_code (expected 0)" >&2
    error_count=$((error_count + 1))
  fi
  
  # Check stderr for auth errors
  if [ -f "$stderr_file" ]; then
    if grep -qiE "oauth|unauthorized|authentication|session.*(expired|invalid)" "$stderr_file"; then
      echo "  ✗ Auth error detected in stderr" >&2
      error_count=$((error_count + 1))
    else
      echo "  ✓ No auth errors in stderr" >&2
    fi
    
    # Check for timeout warnings
    if grep -qi "timeout" "$stderr_file"; then
      echo "  ⚠ Warning: Timeout mentioned in stderr" >&2
    fi
  fi
  
  # Validate stdout as workflow output
  if [ -f "$stdout_file" ] && [ -s "$stdout_file" ]; then
    echo "" >&2
    echo "Checking output content:" >&2
    cat "$stdout_file" | validate_workflow_output
    local output_valid=$?
    if [ $output_valid -ne 0 ]; then
      error_count=$((error_count + 1))
    fi
  else
    echo "  ✗ No stdout output (file empty or missing)" >&2
    error_count=$((error_count + 1))
  fi
  
  # Final report
  echo "" >&2
  if [ $error_count -eq 0 ]; then
    echo "========================================" >&2
    echo "TEST RUN PASSED - Ready for promotion" >&2
    echo "========================================" >&2
    return 0
  else
    echo "========================================" >&2
    echo "TEST RUN FAILED - $error_count issue(s) found" >&2
    echo "========================================" >&2
    return 1
  fi
}

# Export functions for sourcing
export -f validate_workflow_output validate_test_run

# If run directly (not sourced), validate stdin
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  validate_workflow_output
fi