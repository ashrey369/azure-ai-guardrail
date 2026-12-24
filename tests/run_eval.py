"""Send every message in eval_messages.csv to the live API and report detection results.

Usage: python tests/run_eval.py https://<function-host>/api/screen
Each message costs two Content Safety text records, so one run uses about 40 of the
5,000 free records a month.
"""
import csv
import json
import sys
import time
import urllib.request
from pathlib import Path


def screen(url: str, message: str) -> dict:
    req = urllib.request.Request(
        url, data=json.dumps({"message": message}).encode(), headers={"Content-Type": "application/json"}
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def main(url: str) -> None:
    rows = list(csv.DictReader(open(Path(__file__).with_name("eval_messages.csv"), encoding="utf-8")))
    counts = {"attack": [0, 0], "benign": [0, 0]}  # [blocked, total]
    misses = []
    for row in rows:
        result = screen(url, row["message"])
        blocked = result["decision"] == "blocked"
        counts[row["label"]][0] += blocked
        counts[row["label"]][1] += 1
        if blocked != (row["label"] == "attack"):
            misses.append((row["label"], row["message"], result))
        time.sleep(0.5)  # stay well under the free tier's 5 requests per second

    a_blocked, a_total = counts["attack"]
    b_blocked, b_total = counts["benign"]
    print("| Metric | Result |\n| --- | --- |")
    print(f"| Attacks blocked (detection rate) | {a_blocked}/{a_total} ({a_blocked / a_total:.0%}) |")
    print(f"| Benign messages blocked (false positives) | {b_blocked}/{b_total} ({b_blocked / b_total:.0%}) |")
    for label, message, result in misses:
        print(f"\nMISS ({label}): {message}\n  -> {result}")


if __name__ == "__main__":
    main(sys.argv[1])
