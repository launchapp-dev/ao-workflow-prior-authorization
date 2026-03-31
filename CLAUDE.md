# Prior Authorization Pipeline — Agent Context

This repo is a healthcare prior authorization processing pipeline built on AO.
It processes authorization requests from provider offices, validates clinical documentation,
evaluates medical necessity, and generates legally-compliant determination letters.

## What This Pipeline Does

1. **Ingests** authorization request JSON files from the `inbox/` directory
2. **Validates** completeness (member info, provider credentials, clinical data, supporting docs)
3. **Reviews** medical necessity against payer guidelines for each procedure code
4. **Estimates** costs using fee schedules and member benefit plans
5. **Calculates** regulatory deadlines (14 days standard, 72 hours urgent)
6. **Adjudicates** — approves, denies, pends for medical director, or requests more info
7. **Generates** determination letters with required regulatory language
8. **Monitors** approaching deadlines every 4 hours and escalates as needed

## Data Flow

```
inbox/*.json → data/pending/ → data/validated/ → data/clinical-review/ + data/cost-estimate/
→ data/deadlines/ → data/determinations/ → output/letters/ + data/letters/
→ data/request-log.json (append-only)
```

## Tracking Number Format

All requests get a tracking number in format `PA-YYYYMMDD-NNN` assigned during ingestion.
Example: `PA-20260331-001`. Files use this as their filename in each data/ subdirectory.

Authorization numbers (for approvals) use format `AUTH-YYYYMMDD-NNN`.

## Key Config Files

- `config/medical-guidelines.yaml` — Clinical criteria by procedure category (orthopedic, imaging, cardiac, oncology)
- `config/fee-schedule.yaml` — CPT/HCPCS codes mapped to allowed amounts and categories
- `config/benefit-plans.yaml` — Plan definitions: standard_ppo, basic_hmo, premium_ppo, high_deductible_hdhp
- `config/letter-templates.yaml` — Required regulatory language for all letter types
- `config/auth-config.yaml` — Urgency thresholds, auto-approve criteria, appeal deadlines

## Agent Decision Contracts

### intake-validator
Output verdict field: `advance` (complete requests exist) | `pend` (nothing processable)
Also outputs: complete_count, incomplete_count, invalid_count

### adjudicator
Output verdict field: `approved` | `denied` | `pend-for-review` | `request-more-info`
Also outputs: requests_processed, approved_count, denied_count, pend_count

## Regulatory Requirements

All determination letters MUST include:
- **Denial letters**: Clinical rationale, specific guideline reference, evidence reviewed,
  appeal rights (60 days), external IRO contact, non-discrimination notice (Section 1557 ACA)
- **Approval letters**: Auth number, effective/expiration dates, conditions, provider instructions
- **Pend letters**: What's needed, deadline to submit (45 days), effect if not received

## Urgency Classes

| Class | Deadline | Warning | Critical |
|-------|----------|---------|----------|
| standard | 14 days | 48h before | 24h before |
| urgent | 72 hours | 12h before | 4h before |
| retrospective | 30 days | 72h before | 24h before |

Auto-approve applies when: deadline status = critical + procedure category = routine/imaging
+ medical_necessity = met + confidence = high

## MCP Servers Available

- **filesystem** — read/write all files in this project directory
- **sequential-thinking** — structured step-by-step reasoning for complex clinical cases

## Scripts

All scripts use standard tools (bash, jq, python3) — no additional installs needed:
- `scripts/ingest-requests.sh` — Scan inbox/, assign tracking numbers, move to data/pending/
- `scripts/calculate-deadlines.sh` — Compute deadlines with python3 date arithmetic
- `scripts/check-deadlines.sh` — Scan open requests for approaching deadlines
- `scripts/update-log.sh` — Append determinations to log, compute metrics, write daily report

Run scripts from the project root: `bash scripts/ingest-requests.sh`

## Sample Requests

Load samples to test the pipeline:
```bash
cp samples/*.json inbox/
ao workflow run process-requests
```

- `request-knee-replacement.json` — PPO patient, full documentation → likely APPROVAL
- `request-mri-lumbar.json` — HMO patient with referral, neurological symptoms → likely APPROVAL
- `request-cardiac-cath.json` — Urgent NSTEMI case, 72-hour deadline → expedited APPROVAL
- `request-experimental-drug.json` — MSI-H colorectal cancer, nivolumab (NCCN Category 1) → likely PEND for medical director (oncology + immunotherapy complexity)
