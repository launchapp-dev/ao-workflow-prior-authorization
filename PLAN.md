# Prior Authorization Pipeline — Build Plan

## Overview

Healthcare prior authorization pipeline that processes incoming authorization requests,
validates clinical documentation, checks medical necessity against payer guidelines,
estimates costs, makes authorization determinations, and generates determination letters.
Runs daily to process new requests and hourly to monitor approaching regulatory deadlines.

All operations use filesystem MCP for data management and sequential-thinking MCP for
complex medical necessity reasoning. Command phases handle deadline calculations, data
extraction, and report formatting via python3, jq, and standard CLI tools.

---

## Agents (5)

| Agent | Model | Role |
|---|---|---|
| **intake-validator** | claude-haiku-4-5 | Fast triage — validates request completeness, checks required fields, flags missing documentation |
| **clinical-reviewer** | claude-sonnet-4-6 | Deep clinical analysis — evaluates medical necessity against guidelines, reviews clinical evidence |
| **cost-estimator** | claude-haiku-4-5 | Estimates procedure costs, checks benefit limits, calculates member responsibility |
| **adjudicator** | claude-sonnet-4-6 | Makes authorization determination — synthesizes clinical review, cost estimate, and policy rules |
| **letter-generator** | claude-haiku-4-5 | Generates determination letters — approval, denial, pend-for-info, with required regulatory language |

### MCP Servers Used by Agents

- **filesystem** — all agents read/write JSON data files in `data/`
- **sequential-thinking** — clinical-reviewer uses for complex medical necessity reasoning chains

---

## Workflows (2)

### 1. `process-requests` (primary — scheduled daily at 6 AM)

Main pipeline: ingest requests → validate → review → estimate → determine → generate letters.

**Phases:**

1. **ingest-requests** (command)
   - Script: `scripts/ingest-requests.sh`
   - Scans `inbox/` directory for new authorization request JSON files
   - Validates JSON structure with jq
   - Assigns tracking numbers (format: `PA-YYYYMMDD-NNN`)
   - Checks for duplicates against `data/request-log.json`
   - Classifies urgency: standard (14-day), urgent (72-hour), retrospective (30-day)
   - Writes validated requests to `data/pending/{tracking-number}.json`
   - Moves originals to `inbox/processed/`
   - Exit 0 always (individual parse failures logged to `data/errors.json`)

2. **validate-intake** (agent: intake-validator)
   - Reads each request from `data/pending/`
   - Checks completeness against required fields:
     - Member info: ID, name, DOB, plan ID
     - Provider info: NPI, name, tax ID, contact
     - Clinical info: diagnosis codes (ICD-10), procedure codes (CPT/HCPCS), place of service
     - Supporting docs: clinical notes flag, lab results flag, imaging flag
   - For each request produces:
     - `status`: complete / incomplete / invalid
     - `missing_fields[]`: list of what's missing
     - `urgency_verified`: boolean (does clinical data support urgency level?)
     - `duplicate_check`: boolean (similar request in last 90 days?)
   - Writes `data/validated/{tracking-number}.json`
   - Incomplete requests get `status: pend-for-info` and skip to letter generation
   - Decision contract: `{verdict: advance/pend, reasoning, complete_count, incomplete_count}`

3. **review-medical-necessity** (agent: clinical-reviewer)
   - Reads validated requests from `data/validated/` (only status: complete)
   - Reads payer guidelines from `config/medical-guidelines.yaml`
   - For each request, evaluates:
     - **Diagnosis-procedure match**: Does the diagnosis justify the requested procedure?
     - **Clinical criteria**: Does documentation meet medical necessity criteria?
     - **Alternative treatments**: Have conservative/less-invasive options been tried?
     - **Evidence quality**: Are clinical notes, labs, imaging sufficient?
     - **Guideline compliance**: Does request align with payer's clinical pathways?
   - Uses sequential-thinking for complex cases (multiple comorbidities, experimental procedures)
   - Each finding: `{criterion, met: boolean, evidence_cited, notes}`
   - Overall: `{medical_necessity: met/not-met/insufficient-evidence, confidence: high/medium/low}`
   - Writes `data/clinical-review/{tracking-number}.json`

4. **estimate-costs** (agent: cost-estimator)
   - Reads validated requests from `data/validated/`
   - Reads fee schedules from `config/fee-schedule.yaml`
   - Reads member benefit info from `config/benefit-plans.yaml`
   - For each request calculates:
     - **Allowed amount**: procedure cost per fee schedule
     - **Member responsibility**: copay, coinsurance, deductible remaining
     - **Plan maximum**: annual/lifetime benefit limit check
     - **Bundling**: are multiple codes bundled under CCI edits?
     - **Network status**: in-network vs out-of-network cost differential
   - Writes `data/cost-estimate/{tracking-number}.json`
   - Each estimate: `{allowed_amount, member_cost, plan_pays, within_limits: boolean, flags[]}`

5. **calculate-deadlines** (command)
   - Script: `scripts/calculate-deadlines.sh`
   - For each pending request, calculates regulatory deadlines:
     - Standard: 14 calendar days from receipt
     - Urgent: 72 hours from receipt
     - Retrospective: 30 calendar days from receipt
   - Uses `python3` for date arithmetic accounting for weekends/holidays
   - Flags requests within 48 hours of deadline as `critical`
   - Writes `data/deadlines/{tracking-number}.json`
   - Updates `data/deadline-dashboard.json` with summary counts

6. **adjudicate** (agent: adjudicator)
   - Reads clinical review, cost estimate, and deadlines for each request
   - Makes determination based on synthesis:
     - **Approved**: medical necessity met + within benefit limits
     - **Denied**: medical necessity not met OR exceeds plan limits
     - **Pend-for-review**: insufficient evidence, confidence low — needs medical director
     - **Request-more-info**: specific additional documentation needed
   - For denials, must cite:
     - Specific guideline criteria not met
     - Clinical evidence reviewed
     - Alternative covered options
   - Decision contract: `{verdict: approved/denied/pend-for-review/request-more-info, reasoning, guideline_cited, appeal_rights: boolean}`
   - Writes `data/determinations/{tracking-number}.json`

7. **generate-letters** (agent: letter-generator)
   - Reads determinations from `data/determinations/`
   - Reads letter templates from `config/letter-templates.yaml`
   - Generates determination letters with required regulatory content:
     - **Approval letter**: approved procedures, effective dates, authorization number, conditions
     - **Denial letter**: denied procedures, clinical rationale, guideline reference, appeal rights, appeal deadline, independent review info
     - **Pend letter**: what additional info is needed, deadline to submit, contact info
   - Each letter includes required regulatory disclosures (state-specific)
   - Writes letters to `output/letters/{tracking-number}.md`
   - Writes structured data to `data/letters/{tracking-number}.json`

8. **update-log** (command)
   - Script: `scripts/update-log.sh`
   - Appends all processed requests to `data/request-log.json`
   - Updates `data/metrics.json` with:
     - Approval/denial/pend rates
     - Average turnaround time
     - Requests by urgency class
     - Requests by procedure category
   - Generates `output/daily-report.md` summary
   - Uses jq for JSON manipulation and awk for formatting

### 2. `deadline-monitor` (scheduled — every 4 hours)

Monitors approaching deadlines and flags critical items.

**Phases:**

1. **check-deadlines** (command)
   - Script: `scripts/check-deadlines.sh`
   - Scans `data/pending/`, `data/validated/`, `data/clinical-review/` for open requests
   - Calculates hours remaining for each request
   - Flags items within 48 hours (standard) or 12 hours (urgent) of deadline
   - Writes `output/deadline-alerts.md` with escalation list
   - Updates `data/deadline-dashboard.json`

2. **escalation-report** (agent: letter-generator)
   - Reads `output/deadline-alerts.md`
   - Generates escalation summary with recommended actions:
     - Which requests need immediate adjudication
     - Which requests should auto-approve (approaching deadline, low-risk)
     - Which requests need medical director escalation
   - Writes `output/escalation-report.md`

---

## Decision Contracts

### adjudicate verdict
```json
{
  "verdict": "approved | denied | pend-for-review | request-more-info",
  "reasoning": "clinical rationale for determination",
  "guideline_cited": "specific guideline or policy reference",
  "appeal_rights": true,
  "requests_processed": 5,
  "approved_count": 3,
  "denied_count": 1,
  "pend_count": 1
}
```

### validate-intake verdict
```json
{
  "verdict": "advance | pend",
  "reasoning": "summary of validation results",
  "complete_count": 8,
  "incomplete_count": 2,
  "invalid_count": 0
}
```

---

## Directory Layout

```
config/
├── medical-guidelines.yaml    # Payer clinical guidelines and criteria by procedure category
├── fee-schedule.yaml          # Procedure fee schedules (CPT/HCPCS → allowed amount)
├── benefit-plans.yaml         # Member plan definitions (copay, coinsurance, deductible, limits)
├── letter-templates.yaml      # Determination letter templates with regulatory language
└── auth-config.yaml           # Pipeline config (urgency thresholds, deadline rules, auto-approve criteria)

scripts/
├── ingest-requests.sh         # Scan inbox, assign tracking numbers, validate JSON
├── calculate-deadlines.sh     # Compute regulatory deadlines with python3 date math
├── check-deadlines.sh         # Monitor approaching deadlines and flag critical items
└── update-log.sh              # Append to log, compute metrics, generate daily report

inbox/                         # Drop zone for new authorization request JSON files
├── processed/                 # Originals moved here after ingestion

data/
├── pending/{tracking}.json       # Ingested, tracking-numbered requests
├── validated/{tracking}.json     # Intake validation results
├── clinical-review/{tracking}.json  # Medical necessity review findings
├── cost-estimate/{tracking}.json    # Cost estimation results
├── deadlines/{tracking}.json     # Deadline calculations per request
├── determinations/{tracking}.json   # Final adjudication decisions
├── letters/{tracking}.json       # Structured letter data
├── request-log.json              # Append-only history of all processed requests
├── deadline-dashboard.json       # Current deadline status summary
├── metrics.json                  # Running metrics (approval rates, turnaround, etc.)
└── errors.json                   # Processing errors log

output/
├── letters/{tracking}.md        # Generated determination letters
├── daily-report.md              # Daily processing summary
├── deadline-alerts.md           # Current deadline alerts
└── escalation-report.md         # Escalation recommendations

samples/
├── request-knee-replacement.json    # Sample: total knee arthroplasty request
├── request-mri-lumbar.json          # Sample: lumbar MRI request
├── request-cardiac-cath.json        # Sample: cardiac catheterization (urgent)
└── request-experimental-drug.json   # Sample: off-label drug request (likely denial)
```

---

## Config Files

### config/auth-config.yaml
```yaml
urgency_thresholds:
  standard:
    deadline_days: 14
    warning_hours: 48
  urgent:
    deadline_hours: 72
    warning_hours: 12
  retrospective:
    deadline_days: 30
    warning_hours: 72

auto_approve_criteria:
  enabled: true
  conditions:
    - medical_necessity: met
      confidence: high
      cost_within_limits: true
      procedure_category: routine

tracking_format: "PA-{date}-{seq:03d}"
```

### config/medical-guidelines.yaml
```yaml
guidelines:
  orthopedic:
    total_knee_arthroplasty:
      icd10: ["M17.0", "M17.11", "M17.12"]
      cpt: ["27447"]
      criteria:
        - "Documented failure of conservative treatment (6+ months)"
        - "Radiographic evidence of joint degeneration (Kellgren-Lawrence grade 3-4)"
        - "Functional limitation documented (inability to perform ADLs)"
        - "BMI < 40 or documented weight management program"
      required_documentation:
        - "Orthopedic evaluation within 90 days"
        - "Weight-bearing X-rays"
        - "Physical therapy records (minimum 6 weeks)"

  imaging:
    mri_lumbar_spine:
      icd10: ["M54.5", "M51.16", "M51.17", "G55"]
      cpt: ["72148", "72149", "72158"]
      criteria:
        - "Symptoms persisting > 6 weeks despite conservative treatment"
        - "Red flag symptoms (progressive neurological deficit, cauda equina)"
        - "No MRI of same region in prior 12 months"
      required_documentation:
        - "Clinical notes documenting symptoms and duration"
        - "Conservative treatment records"

  cardiac:
    cardiac_catheterization:
      icd10: ["I25.10", "I20.0", "I21.9"]
      cpt: ["93458", "93459", "93460"]
      criteria:
        - "Positive stress test or high-risk clinical presentation"
        - "Acute coronary syndrome presentation"
        - "Documented angina refractory to medical therapy"
      required_documentation:
        - "Stress test results or ED evaluation"
        - "Current medication list"
        - "Cardiology consultation"
```

### config/fee-schedule.yaml
```yaml
fee_schedule:
  "27447":  # Total knee arthroplasty
    description: "Total knee replacement"
    allowed_amount: 28500.00
    facility_fee: 18200.00
    professional_fee: 10300.00
    category: surgical

  "72148":  # MRI lumbar without contrast
    description: "MRI lumbar spine without contrast"
    allowed_amount: 1250.00
    facility_fee: 850.00
    professional_fee: 400.00
    category: imaging

  "93458":  # Left heart catheterization
    description: "Cardiac catheterization, left heart"
    allowed_amount: 8750.00
    facility_fee: 6200.00
    professional_fee: 2550.00
    category: cardiac
```

### config/benefit-plans.yaml
```yaml
plans:
  standard_ppo:
    name: "Standard PPO"
    deductible: 2000
    out_of_pocket_max: 8000
    coinsurance: 0.20
    copay_specialist: 50
    annual_max: null  # unlimited
    requires_referral: false
    in_network_only: false

  basic_hmo:
    name: "Basic HMO"
    deductible: 1500
    out_of_pocket_max: 6000
    coinsurance: 0.15
    copay_specialist: 35
    annual_max: 500000
    requires_referral: true
    in_network_only: true
```

---

## Schedule

```yaml
schedules:
  - id: daily-processing
    cron: "0 6 * * *"
    workflow_ref: process-requests
    enabled: true

  - id: deadline-watch
    cron: "0 */4 * * *"
    workflow_ref: deadline-monitor
    enabled: true
```

Daily processing at 6 AM. Deadline monitoring every 4 hours.

---

## Key Design Decisions

1. **Haiku for validation and cost, Sonnet for clinical and adjudication** — Intake validation
   and cost estimation are structured, rule-based tasks ideal for Haiku's speed. Medical necessity
   review and final adjudication require nuanced clinical reasoning, so they use Sonnet.

2. **Sequential-thinking for complex medical necessity** — Cases with multiple comorbidities,
   experimental procedures, or conflicting evidence need structured reasoning chains. The
   clinical-reviewer uses sequential-thinking MCP for these cases.

3. **Regulatory deadlines drive urgency** — The pipeline respects CMS and state-mandated
   turnaround times (14 days standard, 72 hours urgent). The deadline-monitor workflow
   runs every 4 hours to catch approaching deadlines before they become violations.

4. **Denial letters require specific content** — Federal and state law mandate that denial
   letters include: clinical rationale, specific guideline cited, appeal rights, appeal
   deadline, independent review information. The letter-generator templates enforce this.

5. **Deduplication via request-log.json** — The ingest phase checks the log to avoid
   reprocessing requests. A request is identified by member ID + procedure code + date of
   service combination.

6. **No custom MCP servers needed** — Everything uses filesystem (data I/O), sequential-thinking
   (clinical reasoning), and command phases (python3/jq/awk). Immediately runnable.

7. **Sample data included** — Four sample requests cover the spectrum: routine approval
   (knee replacement with full documentation), standard imaging (MRI), urgent cardiac
   (catheterization), and likely denial (experimental drug). Enables immediate demo.
