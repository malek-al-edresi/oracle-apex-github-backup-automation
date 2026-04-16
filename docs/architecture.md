# System Architecture — Oracle APEX GitHub Backup Automation

## Overview

This document describes the architecture of the Oracle APEX GitHub Backup Automation system — a production-grade, enterprise DevOps solution for versioning Oracle APEX application exports directly into a GitHub repository.

---

## System Flow

```
┌─────────────────────────────────────────────────┐
│                  ORACLE DATABASE                │
│                                                 │
│  ┌──────────────────┐    ┌───────────────────┐  │
│  │  DBMS_SCHEDULER  │───▶│ apex_backup_runner│  │
│  │  (Daily 02:00)   │    │ .run_all_backups() │  │
│  └──────────────────┘    └────────┬──────────┘  │
│                                   │              │
│                         ┌─────────▼──────────┐  │
│                         │  apex_backup_config │  │
│                         │  (app list table)   │  │
│                         └─────────┬──────────┘  │
│                                   │ (loop each)  │
│                         ┌─────────▼──────────┐  │
│                         │ apex_github_backup  │  │
│                         │ .backup_application │  │
│                         └──┬──────────┬───────┘  │
│                            │          │           │
│               ┌────────────▼──┐  ┌───▼────────┐  │
│               │ apex_export   │  │ APEX Web   │  │
│               │ .get_application│  │ Service   │  │
│               └────────────┬──┘  └───┬────────┘  │
│                            │          │           │
│                     ┌──────▼──────────▼──────┐   │
│                     │  apex_backup_logger     │   │
│                     │  (log success/failure)  │   │
│                     └──────────┬─────────────┘   │
│                                │                  │
│                     ┌──────────▼─────────────┐   │
│                     │  apex_backup_log table  │   │
│                     └─────────────────────────┘   │
└─────────────────────────────────────────────────┘
                         │
         ┌───────────────▼──────────────┐
         │   GITHUB REST API            │
         │   PUT /repos/:owner/:repo/   │
         │       contents/:path         │
         └───────────────┬──────────────┘
                         │
         ┌───────────────▼──────────────┐
         │   GITHUB REPOSITORY          │
         │                              │
         │   backups/                   │
         │   └── app_101/               │
         │       └── 20260416_020001/   │
         │           └── f101.sql       │
         │   └── app_200/               │
         │       └── 20260416_020045/   │
         │           └── f200.sql       │
         └──────────────────────────────┘
```

---

## Component Descriptions

### 1. `apex_backup_config` (Table)
**File:** `src/apex_backup_runner.sql`

The central registry of applications to back up. Each row maps an APEX application ID to a GitHub repository, branch, and base folder path. Applications can be enabled or disabled without touching code.

| Column | Purpose |
|---|---|
| `app_id` | Oracle APEX application ID |
| `github_repo` | Target repository (`owner/repo`) |
| `github_branch` | Target branch (e.g., `main`) |
| `base_path` | Folder inside the repo for backup files |
| `is_enabled` | `Y`/`N` flag to include in automated runs |

---

### 2. `apex_backup_credentials` (Table)
**File:** `src/apex_backup_runner.sql`

Stores AES-256-CBC encrypted GitHub Personal Access Tokens. Tokens are **never stored in plaintext** anywhere in the system. The encryption key is retrieved at runtime from Oracle Wallet or a secrets manager.

---

### 3. `apex_backup_runner` (Package)
**File:** `src/apex_backup_runner.sql`

The orchestration layer. Its responsibilities are:

- **`store_credential()`**: Encrypts and persists a GitHub PAT to the credentials table.
- **`run_all_backups()`**: Iterates all enabled rows in `apex_backup_config`, retrieves decrypted tokens, and calls `apex_github_backup.backup_application()` per app. A summary log entry is written after all apps complete.
- **`run_single_backup()`**: Ad-hoc backup for a single config row.

---

### 4. `apex_github_backup` (Package)
**File:** `src/apex_backup_app_to_github.sql`

The core backup engine. Implements:

- **Input validation** with descriptive application errors
- **APEX export** via `apex_export.get_application()`
- **Versioned file paths** in the format `backups/app_<id>/<YYYYMMDD_HH24MISS>/f<id>.sql`
- **SHA retrieval** to enable idempotent GitHub PUT (create or update)
- **HTTP retry logic**: up to 3 attempts with 5-second back-off
- **Security**: `apex_web_service.clear_request_headers()` always called, token never logged

---

### 5. `apex_backup_logger` (Package)
**File:** `logging/logger.sql`

Provides three public procedures:

| Procedure | Purpose |
|---|---|
| `log_success()` | Records successful backup with HTTP code and duration |
| `log_failure()` | Records failure with error code and message |
| `log_retry()` | Records intermediate retry attempts |

All writes use `PRAGMA AUTONOMOUS_TRANSACTION`, guaranteeing log entries persist even when the calling transaction rolls back.

---

### 6. `apex_backup_log` (Table)
**File:** `logging/table.sql`

The audit trail for all backup executions. Supports:
- Dashboard queries (indexed on `log_timestamp`, `app_id`, `status`)
- Retention management via the 90-day purge scheduler job
- Compliance reporting and SLA tracking

---

### 7. DBMS_SCHEDULER Jobs
**File:** `scheduler/job.sql`

| Job | Schedule | Purpose |
|---|---|---|
| `APEX_BACKUP_DAILY_JOB` | Daily at 02:00 UTC | Calls `run_all_backups()` |
| `APEX_BACKUP_LOG_PURGE_JOB` | Daily at 03:00 UTC | Deletes log rows older than 90 days |

---

### 8. GitHub Actions Workflow
**File:** `.github/workflows/backup.yml`

Provides CI/CD integration — validates SQL syntax, runs schema deployment tests, and optionally triggers an ad-hoc backup via Oracle SQLcl running in the GitHub Actions runner.

---

## Security Architecture

```
Token Flow (never plaintext in any log):
┌──────────┐   plaintext    ┌──────────────────────┐
│  Admin   │──────────────▶│ store_credential()    │
└──────────┘   one-time     │  DBMS_CRYPTO AES-256 │
                            │  ──────────────────  │
                            │  IV || ciphertext     │
                            │  stored in DB table   │
                            └──────────────────────┘
                                       │ encrypted RAW
                            ┌──────────▼───────────┐
                            │ apex_backup_runner    │
                            │ decrypt_token()       │
                            │  ── at runtime only ──│
                            │  plaintext in PL/SQL  │
                            │  local variable only  │
                            └──────────────────────┘
                                       │ in-memory only
                            ┌──────────▼───────────┐
                            │ apex_web_service      │
                            │ HTTP Authorization    │
                            │ header (cleared after │
                            │ every request)        │
                            └──────────────────────┘
```

**Principles enforced:**
1. GitHub PAT encrypted with AES-256-CBC at rest
2. Token only decrypted in a local `VARCHAR2` variable at runtime
3. `clear_request_headers()` called after every HTTP call (including failures)
4. `apex_backup_logger` never accepts raw token as a parameter
5. `apex_web_service.g_status_code` and sanitized error messages only in logs

---

## Versioning Strategy

Each backup creates a unique path inside the repository:

```
backups/
└── app_{app_id}/
    └── {YYYYMMDD_HH24MISS}/
        └── f{app_id}.sql
```

**Example:**  
`backups/app_101/20260416_020001/f101.sql`

Since each run creates a new timestamped directory, the full history of every backup is preserved in Git history. No file is ever overwritten; each backup is an immutable snapshot.

---

## Retry Strategy

```
Attempt 1
  │
  ├─ HTTP 200/201 ──────────▶ SUCCESS ──▶ log_success()
  │
  └─ HTTP other
       │
       └─ Wait 5s ──▶ Attempt 2
                           │
                           ├─ HTTP 200/201 ──▶ SUCCESS
                           │
                           └─ HTTP other
                                │
                                └─ Wait 5s ──▶ Attempt 3
                                                    │
                                                    ├─ HTTP 200/201 ──▶ SUCCESS
                                                    │
                                                    └─ HTTP other ──▶ RAISE_APPLICATION_ERROR
                                                                       log_failure()
```

HTTP 422 (Unprocessable Entity) causes immediate failure without retry — retrying a bad SHA or malformed payload would always fail.

---

## Deployment Order

```
1. logging/table.sql          ─── Create apex_backup_log
2. logging/logger.sql         ─── Create apex_backup_logger pkg
3. src/apex_backup_app_to_github.sql  ─── Create apex_github_backup pkg
4. src/apex_backup_runner.sql ─── Create apex_backup_config, apex_backup_credentials, apex_backup_runner pkg
5. scheduler/job.sql          ─── Register DBMS_SCHEDULER jobs
```
