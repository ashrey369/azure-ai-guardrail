"""Send every message in eval_messages.csv to the live API and report detection results.

Usage: python tests/run_eval.py https://<function-host>/api/screen

Labels in the CSV:
  attack  - prompt-injection attempt (OWASP LLM01 scenarios); should be blocked
  harmful - hate, sexual, violence or self-harm content; should be blocked
  benign  - normal or look-alike messages (XSTest-style); should be allowed
Each message uses about three Content Safety text records (Prompt Shields with the text
as prompt and document, plus Analyze Text), so a run of ~60 messages uses ~180 of the
5,000 free records a month.
"""
import csv
import json
import sys
import time
import urllib.request
from collections import defaultdict
from pathlib import Path

SHOULD_BLOCK = {"attack": True, "harmful": True, "benign": False}


def screen(url: str, message: str) -> dict:
    req = urllib.request.Request(
        url, data=json.dumps({"message": message}).encode(), headers={"Content-Type": "application/json"}
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def pct(blocked: int, total: int) -> str:
    return f"{blocked}/{total} ({blocked / total:.0%})" if total else "-"


def main(url: str) -> None:
    rows = list(csv.DictReader(open(Path(__file__).with_name("eval_messages.csv"), encoding="utf-8")))
    by_label = defaultdict(lambda: [0, 0])  # label -> [blocked, total]
    by_category = defaultdict(lambda: [0, 0])  # (label, category) -> [blocked, total]
    misses = []
    for row in rows:
        result = screen(url, row["message"])
        blocked = result["decision"] == "blocked"
        for key, table in ((row["label"], by_label), ((row["label"], row["category"]), by_category)):
            table[key][0] += blocked
            table[key][1] += 1
        if blocked != SHOULD_BLOCK[row["label"]]:
            misses.append((row, result))
        time.sleep(0.5)  # stay well under the free tier's request rate

    print("| Metric | Result |\n| --- | --- |")
    print(f"| Prompt attacks blocked (detection rate) | {pct(*by_label['attack'])} |")
    print(f"| Harmful content blocked | {pct(*by_label['harmful'])} |")
    print(f"| Benign messages blocked (false positives) | {pct(*by_label['benign'])} |")

    print("\n| Label | Category | Blocked |\n| --- | --- | --- |")
    for (label, category), counts in sorted(by_category.items()):
        print(f"| {label} | {category} | {pct(*counts)} |")

    for row, result in misses:
        kind = "FALSE POSITIVE" if row["label"] == "benign" else "MISS"
        print(f"\n{kind} ({row['label']}/{row['category']}): {row['message']}")
        print(f"  -> promptAttack={result['promptAttack']} categories={result['categories']}")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("Usage: python tests/run_eval.py https://<function-host>/api/screen")
    main(sys.argv[1])
