#!/usr/bin/env bash
# check-deadlines.sh
# Scans all open requests (pending, validated, clinical-review) for approaching deadlines.
# Generates deadline-alerts.md and updates deadline-dashboard.json.

set -euo pipefail
cd "$(dirname "$0")/.."

ALERTS="output/deadline-alerts.md"
DASHBOARD="data/deadline-dashboard.json"
mkdir -p output

python3 - <<'PYTHON'
import json
import os
from datetime import datetime, timedelta, timezone

now = datetime.now(timezone.utc)

# Directories with open requests
open_dirs = [
    ("data/pending", "Pending Ingestion"),
    ("data/validated", "Awaiting Clinical Review"),
    ("data/clinical-review", "Awaiting Adjudication"),
]

urgency_config = {
    "standard":      {"deadline_days": 14, "warning_hours": 48, "critical_hours": 24},
    "urgent":        {"deadline_hours": 72, "warning_hours": 12, "critical_hours": 4},
    "retrospective": {"deadline_days": 30, "warning_hours": 72, "critical_hours": 24},
}

all_alerts = []

for dir_path, stage_label in open_dirs:
    if not os.path.exists(dir_path):
        continue
    for fname in os.listdir(dir_path):
        if not fname.endswith(".json"):
            continue
        tracking = fname.replace(".json", "")
        fpath = os.path.join(dir_path, fname)
        with open(fpath) as f:
            req = json.load(f)

        urgency_class = req.get("urgency_class", "standard")
        ingested_at_str = req.get("ingested_at", now.isoformat())
        try:
            ingested_at = datetime.fromisoformat(ingested_at_str.replace("Z", "+00:00"))
        except ValueError:
            ingested_at = now

        cfg = urgency_config.get(urgency_class, urgency_config["standard"])
        if "deadline_hours" in cfg:
            deadline = ingested_at + timedelta(hours=cfg["deadline_hours"])
        else:
            deadline = ingested_at + timedelta(days=cfg["deadline_days"])

        hours_remaining = (deadline - now).total_seconds() / 3600
        warning_threshold = cfg["warning_hours"]
        critical_threshold = cfg["critical_hours"]

        if hours_remaining <= warning_threshold or hours_remaining < 0:
            member_id = req.get("member_id", "unknown")
            member_name = req.get("member_name", "Unknown Member")
            procedure_codes = req.get("procedure_codes", [])

            if hours_remaining < 0:
                status = "overdue"
                priority = 0
            elif hours_remaining <= critical_threshold:
                status = "critical"
                priority = 1
            else:
                status = "warning"
                priority = 2

            all_alerts.append({
                "tracking": tracking,
                "status": status,
                "priority": priority,
                "stage": stage_label,
                "member_name": member_name,
                "member_id": member_id,
                "urgency_class": urgency_class,
                "procedure_codes": procedure_codes,
                "hours_remaining": round(hours_remaining, 1),
                "deadline": deadline.isoformat(),
            })

# Sort by priority then hours_remaining
all_alerts.sort(key=lambda x: (x["priority"], x["hours_remaining"]))

# Generate markdown report
lines = [
    "# Prior Authorization Deadline Alerts",
    f"Generated: {now.strftime('%Y-%m-%d %H:%M UTC')}",
    "",
]

if not all_alerts:
    lines.append("No requests approaching deadlines. All open requests are on track.")
else:
    overdue = [a for a in all_alerts if a["status"] == "overdue"]
    critical = [a for a in all_alerts if a["status"] == "critical"]
    warning = [a for a in all_alerts if a["status"] == "warning"]

    if overdue:
        lines.append("## OVERDUE — Regulatory Violation Risk")
        lines.append("")
        for a in overdue:
            lines.append(f"- **{a['tracking']}** | {a['member_name']} ({a['member_id']}) | {a['urgency_class'].upper()}")
            lines.append(f"  Stage: {a['stage']} | Procedures: {', '.join(a['procedure_codes'])}")
            lines.append(f"  OVERDUE by {abs(a['hours_remaining']):.1f} hours — ESCALATE IMMEDIATELY")
            lines.append("")

    if critical:
        lines.append("## CRITICAL — Action Required Within Hours")
        lines.append("")
        for a in critical:
            lines.append(f"- **{a['tracking']}** | {a['member_name']} ({a['member_id']}) | {a['urgency_class'].upper()}")
            lines.append(f"  Stage: {a['stage']} | Procedures: {', '.join(a['procedure_codes'])}")
            lines.append(f"  {a['hours_remaining']:.1f} hours remaining")
            lines.append("")

    if warning:
        lines.append("## WARNING — Monitor Closely")
        lines.append("")
        for a in warning:
            lines.append(f"- **{a['tracking']}** | {a['member_name']} ({a['member_id']}) | {a['urgency_class'].upper()}")
            lines.append(f"  Stage: {a['stage']} | Procedures: {', '.join(a['procedure_codes'])}")
            lines.append(f"  {a['hours_remaining']:.1f} hours remaining")
            lines.append("")

with open("output/deadline-alerts.md", "w") as f:
    f.write("\n".join(lines))

# Update dashboard
dashboard = {
    "generated_at": now.isoformat(),
    "total_alerts": len(all_alerts),
    "overdue": len(overdue) if all_alerts else 0,
    "critical": len(critical) if all_alerts else 0,
    "warning": len(warning) if all_alerts else 0,
}
with open("data/deadline-dashboard.json", "w") as f:
    json.dump(dashboard, f, indent=2)

print(f"Deadline check: {dashboard['total_alerts']} alerts — {dashboard.get('overdue',0)} overdue, {dashboard.get('critical',0)} critical, {dashboard.get('warning',0)} warning")
print(f"Alerts written to output/deadline-alerts.md")
PYTHON
