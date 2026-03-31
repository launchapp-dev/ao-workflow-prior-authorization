# Prior Authorization Pipeline

Automates healthcare prior authorization — validates requests, checks medical necessity against payer guidelines, adjudicates determinations, and generates legally-compliant approval/denial letters. Runs daily with 4-hour deadline monitoring.

## Workflow Diagram

```
inbox/*.json
     │
     ▼
┌────────────────────┐
│  ingest-requests   │  (command) Assign tracking numbers PA-YYYYMMDD-NNN
│                    │  Classify urgency: standard/urgent/retrospective
└────────┬───────────┘
         │
         ▼
┌────────────────────┐         incomplete/invalid
│  validate-intake   │──────────────────────────────────┐
│  (intake-validator)│  Check all required fields        │
│  Haiku             │  Verify plan rules, HMO referrals │
└────────┬───────────┘                                   │
         │ complete                                       │
    ┌────┴────┐                                          │
    │         │                                          │
    ▼         ▼                                          │
┌──────────┐ ┌──────────────┐                           │
│  review- │ │ estimate-    │  (parallel evaluation)    │
│ medical- │ │ costs        │                           │
│ necessity│ │ (cost-       │                           │
│ (clinical│ │ estimator)   │                           │
│ reviewer)│ │ Haiku        │                           │
│ Sonnet   │ └──────┬───────┘                           │
└──────┬───┘        │                                   │
       │            │                                   │
       ▼            ▼                                   │
┌────────────────────┐                                  │
│ calculate-deadlines│  (command) python3 date math     │
│                    │  Flag critical/warning/on_track  │
└────────┬───────────┘                                  │
         │                                              │
         ▼                                              │
┌────────────────────┐                                  │
│    adjudicate      │  approved ─────────────────────► │
│    (adjudicator)   │  denied ───────────────────────► │
│    Sonnet          │  pend-for-review ──────────────► │
└────────────────────┘  request-more-info ────────────► │
                                                        │
                                                        ▼
                                          ┌─────────────────────┐
                                          │  generate-letters   │
                                          │  (letter-generator) │
                                          │  Haiku              │
                                          └──────────┬──────────┘
                                                     │
                                                     ▼
                                          ┌─────────────────────┐
                                          │    update-log       │
                                          │    (command)        │
                                          │  jq + python3       │
                                          └─────────────────────┘

── deadline-monitor (every 4 hours) ──────────────────────────
┌──────────────────┐      ┌──────────────────────────────────┐
│  check-deadlines │ ───► │       escalation-report          │
│  (command)       │      │       (letter-generator) Haiku   │
└──────────────────┘      └──────────────────────────────────┘
```

## Quick Start

```bash
cd examples/prior-authorization

# Copy sample requests to inbox to try it out
cp samples/*.json inbox/

# Start the daemon
ao daemon start

# Run the main pipeline once
ao workflow run process-requests

# Run deadline monitor
ao workflow run deadline-monitor

# Or let the schedule handle it (daily at 6 AM, deadline check every 4 hours)
ao daemon start --autonomous
```

## Agents

| Agent | Model | Role |
|---|---|---|
| **intake-validator** | claude-haiku-4-5 | Triage — validates completeness of all required fields (member, provider, clinical, docs), checks HMO referral rules, flags duplicates |
| **clinical-reviewer** | claude-sonnet-4-6 | Medical necessity — evaluates diagnosis-procedure match, criterion-by-criterion guideline compliance, uses sequential-thinking MCP for complex cases |
| **cost-estimator** | claude-haiku-4-5 | Financial analysis — calculates allowed amounts, member cost-sharing, CCI bundling edits, benefit limit checks |
| **adjudicator** | claude-sonnet-4-6 | Decision maker — synthesizes clinical + financial + deadline data to approve, deny, pend for medical director, or request more info |
| **letter-generator** | claude-haiku-4-5 | Regulatory letters — generates approval, denial, pend, and request-more-info letters with legally mandated language and appeal rights |

## AO Features Demonstrated

| Feature | Where |
|---|---|
| **Scheduled workflows** | Daily processing at 6 AM; deadline monitor every 4 hours |
| **Decision routing** | `validate-intake` routes incomplete → letters, complete → clinical review |
| **Decision contracts** | `adjudicate` outputs `approved/denied/pend-for-review/request-more-info` verdict |
| **Output contracts** | Structured JSON written at each stage: validated, clinical-review, cost-estimate, deadlines, determinations, letters |
| **Multiple models** | Haiku for structured rule-based tasks; Sonnet for clinical reasoning and adjudication |
| **Sequential thinking MCP** | Clinical reviewer uses structured reasoning for complex multi-comorbidity cases |
| **Command phases** | `ingest-requests.sh` (bash+jq), `calculate-deadlines.sh` (python3 date math), `check-deadlines.sh`, `update-log.sh` |
| **Manual gate bypass** | `pend-for-review` routes to letters immediately (medical director handles outside pipeline) |
| **Multi-workflow system** | `process-requests` (main) + `deadline-monitor` (watchdog) |

## Requirements

### MCP Servers (auto-installed via npx)
- `@modelcontextprotocol/server-filesystem` — data file read/write
- `@modelcontextprotocol/server-sequential-thinking` — clinical reasoning chains

### CLI Tools
- `bash`, `jq`, `python3` — standard on macOS/Linux
- No external API keys required

### AO Daemon
```bash
ao daemon start --autonomous
```

## Directory Layout

```
.ao/workflows/
├── agents.yaml             # 5 agent profiles
├── phases.yaml             # 8 phases: ingest, validate, review, estimate, deadlines, adjudicate, letters, log
├── workflows.yaml          # process-requests + deadline-monitor
├── mcp-servers.yaml        # filesystem + sequential-thinking
└── schedules.yaml          # daily 6 AM + every 4 hours

config/
├── medical-guidelines.yaml # Clinical criteria by procedure category
├── fee-schedule.yaml       # CPT/HCPCS → allowed amounts
├── benefit-plans.yaml      # Plan definitions (PPO, HMO, HDHP)
├── letter-templates.yaml   # Required regulatory letter language
└── auth-config.yaml        # Urgency thresholds, auto-approve rules

scripts/
├── ingest-requests.sh      # Scan inbox, assign PA-YYYYMMDD-NNN tracking numbers
├── calculate-deadlines.sh  # python3 date math for regulatory deadlines
├── check-deadlines.sh      # Scan open requests for approaching deadlines
└── update-log.sh           # Append to log, compute metrics, daily report

inbox/                      # Drop zone for new authorization requests (JSON)
├── processed/              # Originals archived here after ingestion

data/
├── pending/                # Ingested requests awaiting validation
├── validated/              # Intake validation results
├── clinical-review/        # Medical necessity findings
├── cost-estimate/          # Financial analysis results
├── deadlines/              # Deadline calculations
├── determinations/         # Final adjudication decisions
├── letters/                # Structured letter data (JSON)
├── request-log.json        # Append-only processing history
├── deadline-dashboard.json # Current deadline status
├── metrics.json            # Running approval rates, turnaround stats
└── errors.json             # Processing error log

output/
├── letters/                # Human-readable determination letters (Markdown)
├── daily-report.md         # Daily processing summary
├── deadline-alerts.md      # Upcoming deadline alert list
└── escalation-report.md    # Escalation recommendations for PA ops team

samples/
├── request-knee-replacement.json  # Routine approval — full documentation
├── request-mri-lumbar.json        # Standard imaging — 6-week conservative care
├── request-cardiac-cath.json      # Urgent — NSTEMI, 72-hour deadline
└── request-experimental-drug.json # Nivolumab for MSI-H colon cancer (pend for review)
```

## Regulatory Context

US prior authorization is governed by:
- **CMS regulations**: 14-day standard / 72-hour urgent turnaround requirements
- **State insurance codes**: Vary by state, add additional requirements
- **ACA Section 1557**: Non-discrimination notices required in all communications
- **ERISA**: External independent review rights for denied claims
- **21st Century Cures Act**: Interoperability requirements for PA data exchange

This pipeline respects these requirements through deadline tracking, regulatory letter language templates, external IRO contact information, and appeal rights documentation in all denial letters.
