#!/usr/bin/env bash
# Headless control client for the LM / Apex router daemon.
# Talks to its root-only Unix control socket. Run as root.
set -euo pipefail

SOCK="/tmp/apex-ua-net-lmcl-82bf42b23026/control.sock"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'USAGE'
Usage: lmproxy-ctl COMMAND [ARG...]

Commands:
  state [job-id]           Read daemon state (or poll a job)
  branding                 Read verified brand color and diagnostics policy
  diagnostics [on|off]     Read diagnostics, or toggle the 15-minute lease
  login FILE|-             Login using JSON {"email":"...","password":"..."}
                           from FILE or stdin; password never enters argv
  logout                   Clear the login session and stop the proxy
  start                    Start the proxy with the current subscription
  stop                     Stop the proxy, keeping the login session
  refresh                  Fetch a new token and subscription once
  account                  Refresh account information
  mode rule|global|direct  Switch the core routing mode
  settings JSON            Update settings, e.g. '{"allow_lan":true}'
  select NODE-ID           Select a node in a manual group
  delay NODE-ID            Measure delay for one node
  diagnose NODE-ID         Run staged line diagnosis for one node
  ipv6 on|off              Enable/disable IPv6 auto-detection and reload
  sync_clock               Calibrate the router system clock
  raw ACTION [JSON]        Send an arbitrary action without polling
  job JOB-ID               Poll a background job once

Long-running actions wait for their background job (up to 160 seconds) and
print the final JSON response. Use jq to inspect fields.
USAGE
}

require_tools() {
  command -v curl >/dev/null 2>&1 || die "curl not found"
  command -v jq >/dev/null 2>&1 || die "jq not found"
}

require_socket() {
  [ -S "$SOCK" ] || die "control socket not ready: $SOCK missing (systemctl status lmproxy)"
}

post() {
  local action="$1" body="$2"
  curl -sS --max-time 165 --unix-socket "$SOCK" -X POST \
    -H 'Content-Type: application/json' -H 'Accept: application/json' \
    --data-binary "$body" "http://localhost/$action"
}

# Print the response and return non-zero on ok:false. If the response is a
# pending background job, poll state with its job id until it completes.
finish_response() {
  local response="$1" pending job deadline now
  pending=$(printf '%s' "$response" | jq -r '.pending // false' 2>/dev/null || printf 'false')
  while [ "$pending" = "true" ]; do
    job=$(printf '%s' "$response" | jq -r '.job // empty' 2>/dev/null || true)
    case "$job" in
      '' | *[!0-9]*) die "control response has no numeric job id" ;;
    esac
    deadline=$(( $(date +%s) + 160 ))
    while :; do
      response=$(post state "{\"job\":$job}") || die "lost control socket while polling job $job"
      pending=$(printf '%s' "$response" | jq -r '.pending // false' 2>/dev/null || printf 'false')
      [ "$pending" = "true" ] || break
      now=$(date +%s)
      [ "$now" -lt "$deadline" ] || { printf '%s\n' "$response"; die "timed out waiting for job $job"; }
      sleep 0.7
    done
  done
  printf '%s\n' "$response"
  if printf '%s' "$response" | jq -e '.ok == false' >/dev/null 2>&1; then
    return 1
  fi
  return 0
}

action_request() {
  local action="$1" body="$2" response
  response=$(post "$action" "$body") || die "control request failed: $action"
  finish_response "$response"
}

require_tools
[ $# -ge 1 ] || { usage >&2; exit 2; }
cmd="$1"
shift

case "$cmd" in
  -h | --help | help)
    usage
    ;;
  state)
    require_socket
    if [ $# -ge 1 ]; then
      case "$1" in '' | *[!0-9]*) die "job id must be numeric" ;; esac
      action_request state "{\"job\":$1}"
    else
      action_request state '{}'
    fi
    ;;
  branding)
    require_socket
    action_request branding '{}'
    ;;
  diagnostics)
    require_socket
    case "${1:-}" in
      '') action_request diagnostics '{}' ;;
      on) action_request diagnostics '{"enabled":true}' ;;
      off) action_request diagnostics '{"enabled":false}' ;;
      *) die "usage: lmproxy-ctl diagnostics [on|off]" ;;
    esac
    ;;
  login)
    [ $# -eq 1 ] || die "usage: lmproxy-ctl login <json-file|->"
    require_socket
    if [ "$1" = "-" ]; then
      response=$(curl -sS --max-time 165 --unix-socket "$SOCK" -X POST \
        -H 'Content-Type: application/json' -H 'Accept: application/json' \
        --data-binary @- http://localhost/login) || die "login request failed"
    else
      [ -r "$1" ] || die "account file not readable: $1"
      response=$(curl -sS --max-time 165 --unix-socket "$SOCK" -X POST \
        -H 'Content-Type: application/json' -H 'Accept: application/json' \
        --data-binary "@$1" http://localhost/login) || die "login request failed"
    fi
    finish_response "$response"
    ;;
  logout | start | stop | refresh | account | sync_clock)
    require_socket
    action_request "$cmd" '{}'
    ;;
  mode)
    [ $# -eq 1 ] || die "usage: lmproxy-ctl mode rule|global|direct"
    case "$1" in rule | global | direct) ;; *) die "mode must be rule, global or direct" ;; esac
    require_socket
    action_request mode "$(jq -cn --arg mode "$1" '{mode:$mode}')"
    ;;
  settings)
    [ $# -eq 1 ] || die "usage: lmproxy-ctl settings '<json>'"
    printf '%s' "$1" | jq -e 'type == "object"' >/dev/null 2>&1 || die "settings must be a JSON object"
    require_socket
    action_request settings "$1"
    ;;
  select | delay | diagnose)
    [ $# -eq 1 ] && [ -n "$1" ] || die "usage: lmproxy-ctl $cmd <node-id>"
    require_socket
    action_request "$cmd" "$(jq -cn --arg id "$1" '{id:$id}')"
    ;;
  ipv6)
    [ $# -eq 1 ] || die "usage: lmproxy-ctl ipv6 on|off"
    case "$1" in
      on | false) value=false ;;
      off | true) value=true ;;
      *) die "ipv6 must be on or off" ;;
    esac
    require_socket
    action_request ipv6 "$(jq -cn --argjson off "$value" '{off:$off}')"
    ;;
  raw)
    [ $# -ge 1 ] && [ $# -le 2 ] || die "usage: lmproxy-ctl raw <action> [json]"
    require_socket
    body="${2:-}"
    [ -n "$body" ] || body='{}'
    printf '%s' "$body" | jq -e '.' >/dev/null 2>&1 || die "raw body must be valid JSON"
    post "$1" "$body"
    printf '\n'
    ;;
  job)
    [ $# -eq 1 ] || die "usage: lmproxy-ctl job <id>"
    case "$1" in '' | *[!0-9]*) die "job id must be numeric" ;; esac
    require_socket
    action_request state "{\"job\":$1}"
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
