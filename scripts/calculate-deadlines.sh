#!/usr/bin/env bash
# calculate-deadlines.sh
# Computes regulatory deadlines for each pending request using python3 for date arithmetic.
# Flags requests within warning/critical windows.

set -euo pipefail
cd "$(dirname "$0")/.."

PENDING="data/pending"
DEADLINES="data/deadlines"
DASHBOARD="data/deadline-dashboard.json"

mkdir -p "$DEADLINES"

python3 - <<'PYTHON'
import json
import os
import sys
from datetime import datetime, timedelta, timezone

PENDING_DIR = "data/pending"
DEADLINE_DIR = "data/deadlines"
DASHBOARD_PATH = "data/deadline-dashboard.json"
CONFIG_PATH = "config/auth-config.yaml"

# Parse auth-config thresholds (simple YAML parse for known structure)
urgency_config = {
    "standard":      {"deadline_days": 14, "warning_hours": 48, "critical_hours": 24},
    "urgent":        {"deadline_hours": 72, "warning_hours": 12, "critical_hours": 4},
    "retrospective": {"deadline_days": 30, "warning_hours": 72, "critical_hours": 24},
}

now = datetime.now(timezone.utc)
summary = {"total": 0, "on_track": 0, "warning": 0, "critical": 0, "overdue": 0}
pending_files = [f for f in os.listdir(PENDING_DIR) if f.endswith(".json")]

for fname in pending_files:
    tracking = fname.replace(".json", "")
    fpath = os.path.join(PENDING_DIR, fname)

    with open(fpath) as f:
        req = json.load(f)

    urgency_class = req.get("urgency_class", "standard")
    ingested_at_str = req.get("ingested_at", now.isoformat())

    try:
        ingested_at = datetime.fromisoformat(ingested_at_str.replace("Z", "+00:00"))
    except ValueError:
        ingested_at = now

    cfg = urgency_config.get(urgency_class, urgency_config["standard"])

    # Calculate deadline
    if "deadline_hours" in cfg:
        deadline = ingested_at + timedelta(hours=cfg["deadline_hours"])
    else:
        deadline = ingested_at + timedelta(days=cfg["deadline_days"])

    hours_remaining = (deadline - now).total_seconds() / 3600
    warning_threshold = cfg["warning_hours"]
    critical_threshold = cfg["critical_hours"]

    if hours_remaining < 0:
        status = "overdue"
    elif hours_remaining <= critical_threshold:
        status = "critical"
    elif hours_remaining <= warning_threshold:
        status = "warning"
    else:
        status = "on_track"

    deadline_data = {
        "tracking_number": tracking,
        "urgency_class": urgency_class,
        "ingested_at": ingested_at.isoformat(),
        "deadline": deadline.isoformat(),
        "hours_remaining": round(hours_remaining, 1),
        "deadline_status": status,
        "warning_threshold_hours": warning_threshold,
        "critical_threshold_hours": critical_threshold,
        "calculated_at": now.isoformat()
    }

    out_path = os.path.join(DEADLINE_DIR, f"{tracking}.json")
    with open(out_path, "w") as f:
        json.dump(deadline_data, f, indent=2)

    summary["total"] += 1
    summary[status] = summary.get(status, 0) + 1
    print(f"{tracking}: {status} ({hours_remaining:.1f}h remaining, deadline {deadline.strftime('%Y-%m-%d %H:%M UTC')})")

summary["updated_at"] = now.isoformat()
with open(DASHBOARD_PATH, "w") as f:
    json.dump(summary, f, indent=2)

print(f"\nDeadline summary: {summary['total']} requests — {summary['critical']} critical, {summary['warning']} warning, {summary['overdue']} overdue")
PYTHON
