#!/usr/bin/env bash
# update-log.sh
# Appends processed requests to request-log.json, computes metrics,
# generates daily-report.md, and archives processed data files.

set -euo pipefail
cd "$(dirname "$0")/.."

LOG="data/request-log.json"
METRICS="data/metrics.json"
REPORT="output/daily-report.md"

mkdir -p output
[ -f "$LOG" ] || echo '[]' > "$LOG"

TODAY=$(date +%Y-%m-%d)

python3 - <<PYTHON
import json
import os
from datetime import datetime, timezone

now = datetime.now(timezone.utc)
log_path = "data/request-log.json"
metrics_path = "data/metrics.json"
report_path = "output/daily-report.md"

with open(log_path) as f:
    log = json.load(f)

# Collect all determinations
det_dir = "data/determinations"
letter_dir = "data/letters"
new_entries = []
metrics_delta = {"approved": 0, "denied": 0, "pend_for_review": 0, "request_more_info": 0, "total": 0}

if os.path.exists(det_dir):
    existing_tracking = {entry["tracking_number"] for entry in log}

    for fname in os.listdir(det_dir):
        if not fname.endswith(".json"):
            continue
        tracking = fname.replace(".json", "")
        if tracking in existing_tracking:
            continue

        det_path = os.path.join(det_dir, fname)
        with open(det_path) as f:
            det = json.load(f)

        # Get validated request for metadata
        val_path = os.path.join("data/validated", fname)
        metadata = {}
        if os.path.exists(val_path):
            with open(val_path) as f:
                val = json.load(f)
            metadata = {
                "member_id": val.get("member_id", ""),
                "plan_id": val.get("plan_id", ""),
                "procedure_codes": val.get("procedure_codes", []),
                "urgency_class": val.get("urgency_class", "standard"),
            }

        entry = {
            "tracking_number": tracking,
            "determination": det.get("determination", "unknown"),
            "decided_at": det.get("decided_at", now.isoformat()),
            "processed_date": now.strftime("%Y-%m-%d"),
            **metadata
        }
        new_entries.append(entry)

        det_val = det.get("determination", "unknown")
        if det_val == "approved":
            metrics_delta["approved"] += 1
        elif det_val == "denied":
            metrics_delta["denied"] += 1
        elif det_val == "pend-for-review":
            metrics_delta["pend_for_review"] += 1
        else:
            metrics_delta["request_more_info"] += 1
        metrics_delta["total"] += 1

log.extend(new_entries)
with open(log_path, "w") as f:
    json.dump(log, f, indent=2)

# Load and update metrics
if os.path.exists(metrics_path):
    with open(metrics_path) as f:
        metrics = json.load(f)
else:
    metrics = {"approved": 0, "denied": 0, "pend_for_review": 0, "request_more_info": 0, "total": 0, "history": []}

for k in ["approved", "denied", "pend_for_review", "request_more_info", "total"]:
    metrics[k] = metrics.get(k, 0) + metrics_delta[k]

# Calculate rates
total = metrics["total"]
if total > 0:
    metrics["approval_rate"] = round(metrics["approved"] / total * 100, 1)
    metrics["denial_rate"] = round(metrics["denied"] / total * 100, 1)
    metrics["pend_rate"] = round((metrics["pend_for_review"] + metrics["request_more_info"]) / total * 100, 1)
else:
    metrics["approval_rate"] = 0
    metrics["denial_rate"] = 0
    metrics["pend_rate"] = 0

metrics["last_updated"] = now.isoformat()
with open(metrics_path, "w") as f:
    json.dump(metrics, f, indent=2)

# Generate daily report
today_str = now.strftime("%Y-%m-%d")
today_entries = [e for e in new_entries]

report_lines = [
    f"# Prior Authorization Daily Report",
    f"Date: {today_str}",
    f"Generated: {now.strftime('%Y-%m-%d %H:%M UTC')}",
    "",
    "## Today's Processing Summary",
    f"",
    f"| Metric | Count |",
    f"|--------|-------|",
    f"| New Requests Processed | {metrics_delta['total']} |",
    f"| Approved | {metrics_delta['approved']} |",
    f"| Denied | {metrics_delta['denied']} |",
    f"| Pend for Medical Director | {metrics_delta['pend_for_review']} |",
    f"| Request More Info | {metrics_delta['request_more_info']} |",
    "",
    "## Cumulative Metrics (All Time)",
    "",
    f"| Metric | Value |",
    f"|--------|-------|",
    f"| Total Processed | {metrics['total']} |",
    f"| Approval Rate | {metrics['approval_rate']}% |",
    f"| Denial Rate | {metrics['denial_rate']}% |",
    f"| Pend Rate | {metrics['pend_rate']}% |",
    "",
]

if today_entries:
    report_lines += [
        "## Today's Determinations",
        "",
    ]
    for entry in today_entries:
        det = entry["determination"].upper().replace("-", " ")
        procs = ", ".join(entry.get("procedure_codes", []))
        report_lines.append(f"- **{entry['tracking_number']}** — {det} | Member: {entry.get('member_id','N/A')} | Procedures: {procs}")
    report_lines.append("")

with open(report_path, "w") as f:
    f.write("\n".join(report_lines))

print(f"Log updated: {len(new_entries)} new entries appended")
print(f"Metrics: {metrics['total']} total, {metrics['approval_rate']}% approval rate")
print(f"Daily report written to {report_path}")
PYTHON
