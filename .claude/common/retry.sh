#!/bin/bash
# Shared retry utilities for workflow scripts
# Compatible with bash 3.2+ (macOS default)
# Source this file to get retry_with_backoff and related functions

# Retry a command with exponential backoff
# Usage: result=$(retry_with_backoff [max_attempts] [initial_delay] command args...)
# Example: result=$(retry_with_backoff 3 2 mcpc_call --json @apify tools-list)
retry_with_backoff() {
  local max_attempts=${RETRY_MAX_ATTEMPTS:-3}
  local delay=${RETRY_INITIAL_DELAY:-2}

  # Check if first arg is a number (max_attempts override)
  if [[ "$1" =~ ^[0-9]+$ ]]; then
    max_attempts=$1
    shift
  fi

  # Check if next arg is a number (delay override)
  if [[ "$1" =~ ^[0-9]+$ ]]; then
    delay=$1
    shift
  fi

  local attempt=1
  local result

  while [ $attempt -le $max_attempts ]; do
    if result=$("$@" 2>&1); then
      echo "$result"
      return 0
    fi

    if [ $attempt -lt $max_attempts ]; then
      echo "  Attempt $attempt/$max_attempts failed, retrying in ${delay}s..." >&2
      sleep $delay
      delay=$((delay * 2))  # Exponential backoff
    fi
    attempt=$((attempt + 1))
  done

  echo "ERROR: All $max_attempts attempts failed" >&2
  echo "$result"  # Return last result even on failure
  return 1
}

# Retry with jitter (adds randomness to prevent thundering herd)
# Usage: result=$(retry_with_jitter command args...)
retry_with_jitter() {
  local max_attempts=${RETRY_MAX_ATTEMPTS:-3}
  local base_delay=${RETRY_INITIAL_DELAY:-2}
  local attempt=1
  local result

  while [ $attempt -le $max_attempts ]; do
    if result=$("$@" 2>&1); then
      echo "$result"
      return 0
    fi

    if [ $attempt -lt $max_attempts ]; then
      # Add jitter: base_delay * 2^attempt + random(0-1000ms)
      local jitter=$((RANDOM % 1000))
      # Use awk instead of bc for better compatibility
      local delay=$(awk "BEGIN {printf \"%.3f\", $base_delay * (2 ^ $attempt) + $jitter / 1000}")
      echo "  Attempt $attempt/$max_attempts failed, retrying in ${delay}s..." >&2
      sleep "$delay"
    fi
    attempt=$((attempt + 1))
  done

  echo "ERROR: All $max_attempts attempts failed" >&2
  echo "$result"
  return 1
}

# Retry only on specific error patterns
# Usage: result=$(retry_on_error "timeout|connection" command args...)
retry_on_error() {
  local error_pattern=$1
  shift

  local max_attempts=${RETRY_MAX_ATTEMPTS:-3}
  local delay=${RETRY_INITIAL_DELAY:-2}
  local attempt=1
  local result
  local exit_code

  while [ $attempt -le $max_attempts ]; do
    result=$("$@" 2>&1)
    exit_code=$?

    if [ $exit_code -eq 0 ]; then
      echo "$result"
      return 0
    fi

    # Check if error matches pattern
    if ! echo "$result" | grep -qiE "$error_pattern"; then
      # Error doesn't match pattern, don't retry
      echo "$result"
      return $exit_code
    fi

    if [ $attempt -lt $max_attempts ]; then
      echo "  Attempt $attempt/$max_attempts failed (matched: $error_pattern), retrying in ${delay}s..." >&2
      sleep $delay
      delay=$((delay * 2))
    fi
    attempt=$((attempt + 1))
  done

  echo "ERROR: All $max_attempts attempts failed" >&2
  echo "$result"
  return 1
}

# Circuit breaker - stop retrying after too many failures in a time window
# Uses file-based state for bash 3.2 compatibility (no associative arrays)
# Usage: circuit_breaker_call "service_name" command args...
#
# State is stored in /tmp/circuit-breaker-{service}.state with format:
#   Line 1: failure count
#   Line 2: last failure timestamp
circuit_breaker_call() {
  local service=$1
  shift

  local threshold=${CIRCUIT_THRESHOLD:-5}
  local reset_time=${CIRCUIT_RESET_TIME:-60}
  local now=$(date +%s)
  
  # Sanitize service name for filename
  local safe_service=$(echo "$service" | tr -cd 'a-zA-Z0-9_-')
  local state_file="/tmp/circuit-breaker-${safe_service}.state"

  # Read current state from file
  local failures=0
  local last_failure=0
  
  if [ -f "$state_file" ]; then
    failures=$(sed -n '1p' "$state_file" 2>/dev/null || echo 0)
    last_failure=$(sed -n '2p' "$state_file" 2>/dev/null || echo 0)
    # Validate they're numbers
    [[ "$failures" =~ ^[0-9]+$ ]] || failures=0
    [[ "$last_failure" =~ ^[0-9]+$ ]] || last_failure=0
  fi

  # Check if circuit is open (too many recent failures)
  if [ "$failures" -ge "$threshold" ]; then
    local time_since=$((now - last_failure))
    if [ "$time_since" -lt "$reset_time" ]; then
      local wait_remaining=$((reset_time - time_since))
      echo "ERROR: Circuit breaker OPEN for '$service' ($failures failures in last ${reset_time}s, wait ${wait_remaining}s)" >&2
      return 1
    else
      # Reset circuit after timeout (half-open state)
      echo "Circuit breaker reset for '$service' after ${time_since}s cooldown" >&2
      failures=0
    fi
  fi

  # Try the command
  local result
  local exit_code
  result=$("$@" 2>&1)
  exit_code=$?

  if [ $exit_code -eq 0 ]; then
    # Success - reset failure count
    echo "0" > "$state_file"
    echo "0" >> "$state_file"
    echo "$result"
    return 0
  else
    # Failure - increment counter
    failures=$((failures + 1))
    echo "$failures" > "$state_file"
    echo "$now" >> "$state_file"
    
    if [ "$failures" -ge "$threshold" ]; then
      echo "Circuit breaker TRIPPED for '$service' ($failures failures)" >&2
    fi
    
    echo "$result"
    return $exit_code
  fi
}

# Reset a circuit breaker manually
# Usage: circuit_breaker_reset "service_name"
circuit_breaker_reset() {
  local service=$1
  local safe_service=$(echo "$service" | tr -cd 'a-zA-Z0-9_-')
  local state_file="/tmp/circuit-breaker-${safe_service}.state"
  
  rm -f "$state_file"
  echo "Circuit breaker reset for '$service'" >&2
}

# Get circuit breaker status
# Usage: circuit_breaker_status "service_name"
circuit_breaker_status() {
  local service=$1
  local safe_service=$(echo "$service" | tr -cd 'a-zA-Z0-9_-')
  local state_file="/tmp/circuit-breaker-${safe_service}.state"
  
  local threshold=${CIRCUIT_THRESHOLD:-5}
  local reset_time=${CIRCUIT_RESET_TIME:-60}
  local now=$(date +%s)
  
  if [ ! -f "$state_file" ]; then
    echo "CLOSED (no failures recorded)"
    return 0
  fi
  
  local failures=$(sed -n '1p' "$state_file" 2>/dev/null || echo 0)
  local last_failure=$(sed -n '2p' "$state_file" 2>/dev/null || echo 0)
  [[ "$failures" =~ ^[0-9]+$ ]] || failures=0
  [[ "$last_failure" =~ ^[0-9]+$ ]] || last_failure=0
  
  local time_since=$((now - last_failure))
  
  if [ "$failures" -ge "$threshold" ] && [ "$time_since" -lt "$reset_time" ]; then
    local wait_remaining=$((reset_time - time_since))
    echo "OPEN ($failures failures, resets in ${wait_remaining}s)"
    return 1
  elif [ "$failures" -ge "$threshold" ]; then
    echo "HALF-OPEN (ready to test, had $failures failures)"
    return 0
  else
    echo "CLOSED ($failures/$threshold failures, last ${time_since}s ago)"
    return 0
  fi
}

# Export functions
export -f retry_with_backoff retry_with_jitter retry_on_error
export -f circuit_breaker_call circuit_breaker_reset circuit_breaker_status