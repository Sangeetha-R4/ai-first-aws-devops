#!/usr/bin/env bash
#
# log-summary.sh — count log lines by severity
#
# Usage:
#   ./log-summary.sh <path-to-logfile> [--json]
#
#   --json   emit one JSON object instead of the text summary
#
# Exit codes:
#   0  summary produced, no errors in log
#   1  summary produced, but the log contains ERROR lines
#   2  bad input (no argument, too many arguments, file missing/unreadable)
#

set -uo pipefail

JSON=0
POSITIONAL=()

# ---------- 1. validate arguments ----------
# Separate flags from the positional logfile path, so --json can appear
# before or after it: log-summary.sh --json app.log == log-summary.sh app.log --json
while [ $# -gt 0 ]; do
  case "$1" in
    --json)    JSON=1; shift ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    -*)        echo "Unknown option: $1" >&2; exit 2 ;;
    *)         POSITIONAL+=("$1"); shift ;;
  esac
done

if [ ${#POSITIONAL[@]} -ne 1 ]; then
  echo "usage: $(basename "$0") <path-to-logfile> [--json]" >&2
  exit 2
fi

LOGFILE="${POSITIONAL[0]}"

# ---------- 2. validate the file ----------
# TODO: check that $LOGFILE exists and is a readable regular file.
#       hint: [ -f "$LOGFILE" ] and [ -r "$LOGFILE" ]
#       if not: print an error to stderr and exit 2
#
if [ ! -f "$LOGFILE" ] || [ ! -r "$LOGFILE" ]; then
echo "$LOGFILE does not exist and not readable" >&2
exit 2 
fi


# ---------- 3. count lines ----------
# TODO: count the TOTAL number of lines.
#       hint: wc -l < "$LOGFILE"
#
TOTAL=$(wc -l < "$LOGFILE")
ERRORS=$(grep -c "ERROR" "$LOGFILE")
WARNS=$(grep -c "WARN" "$LOGFILE")
INFOS=$(grep -c "INFO" "$LOGFILE")



# ---------- 4. print the summary ----------
if [ "$JSON" -eq 1 ]; then
  printf '{"file":"%s","total":%d,"error":%d,"warn":%d,"info":%d}\n' \
    "$LOGFILE" "$TOTAL" "$ERRORS" "$WARNS" "$INFOS"
else
  echo "=== LOG SUMMARY: $LOGFILE ==="
  echo "  total  : $TOTAL"
  echo "  ERROR  : $ERRORS"
  echo "  WARN   : $WARNS"
  echo "  INFO   : $INFOS"
fi


# ---------- 5. exit with the right code ----------
# TODO: if ERROR count is greater than 0 -> exit 1
#       otherwise -> exit 0
#
# YOUR CODE HERE
if [ "$ERRORS" -gt 0 ]; then
    exit 1
fi
exit 0 
