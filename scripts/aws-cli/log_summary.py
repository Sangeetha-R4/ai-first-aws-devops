#!/usr/bin/env python3
"""
log_summary.py - count log lines by severity

Python port of log-summary.sh. Same job, same exit codes.

Usage:
    python log_summary.py <path-to-logfile> [--json]

    --json   emit one JSON object instead of the text summary

Exit codes:
    0  summary produced, no errors in log
    1  summary produced, but the log contains ERROR lines
    2  bad input (no argument, too many arguments, file missing/unreadable)
"""

import argparse
import json
import os
import sys


def main():
    # ---------- 1. parse arguments ----------
    # argparse handles: missing arg, too many args, --help, and exits 2 on error,
    # which is exactly the documented contract. No manual sys.argv counting needed.
    parser = argparse.ArgumentParser(
        description="count log lines by severity",
        epilog="exit codes: 0 no errors in log, 1 errors found, 2 bad input",
    )
    parser.add_argument("logfile", help="path to the log file")
    parser.add_argument(
        "--json",
        action="store_true",
        help="emit one JSON object instead of the text summary",
    )
    args = parser.parse_args()

    logfile = args.logfile

    # ---------- 2. validate the file ----------
    # TODO: check the file exists AND is readable.
    #       Python: os.path.isfile(logfile) and os.access(logfile, os.R_OK)
    #       If not: print an error to stderr, then sys.exit(2)
    #
    # YOUR CODE HERE
    if not os.path.isfile(logfile) or not os.access(logfile, os.R_OK) :
       print(f"Error: {logfile} is missing or not readable", file=sys.stderr)
       sys.exit(2)


    # ---------- 3. read the file ----------
    # TODO: read all lines into a list called `lines`.
    #       Python: with open(logfile) as f:  lines = f.read().splitlines()
    #
    # YOUR CODE HERE
    with open(logfile) as f:
        lines = f.read().splitlines()



    # ---------- 4. count ----------
    # TODO: total = number of lines
    #       errors = number of lines containing "ERROR"
    #       warns  = number of lines containing "WARN"
    #       infos  = number of lines containing "INFO"
    #
    #   hint: sum(1 for l in lines if "ERROR" in l)
    #   OR use Counter, like the test you just ran.
    #
    # YOUR CODE HERE
    total = len(lines)
    errors = sum(1 for l in lines if "ERROR" in l)
    warns = sum(1 for l in lines if "WARN" in l)
    infos = sum(1 for l in lines if "INFO" in l)



    # ---------- 5. print the summary ----------
    if args.json:
        print(json.dumps({
            "file": logfile,
            "total": total,
            "error": errors,
            "warn": warns,
            "info": infos,
        }))
    else:
        print(f"=== LOG SUMMARY: {logfile} ===")
        print(f"  total  : {total}")
        print(f"  ERROR  : {errors}")
        print(f"  WARN   : {warns}")
        print(f"  INFO   : {infos}")
    


    # ---------- 6. exit with the right code ----------
    # TODO: if errors > 0 -> sys.exit(1)
    #       otherwise     -> sys.exit(0)
    #
    # YOUR CODE HERE
    if errors > 0:
       sys.exit(1)
    else:
       sys.exit(0)


if __name__ == "__main__":
    main()
