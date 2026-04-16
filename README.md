# Oracle APEX GitHub Backup Automation

<p align="center">
  <img src="https://img.shields.io/badge/Oracle%20APEX-19.1+-F00000?style=for-the-badge&logo=oracle&logoColor=white" alt="Oracle APEX">
  <img src="https://img.shields.io/badge/Oracle%20DB-19c+-F00000?style=for-the-badge&logo=oracle&logoColor=white" alt="Oracle DB">
  <img src="https://img.shields.io/badge/GitHub%20Actions-CI%2FCD-2088FF?style=for-the-badge&logo=github-actions&logoColor=white" alt="GitHub Actions">
  <img src="https://img.shields.io/badge/License-Apache%202.0-blue?style=for-the-badge" alt="License">
  <img src="https://img.shields.io/badge/Version-3.0-green?style=for-the-badge" alt="Version">
</p>

---

## Overview

**Oracle APEX GitHub Backup Automation** is a production-grade, enterprise DevOps system that automates the version-controlled backup of Oracle APEX applications directly to a GitHub repository.

This is not a simple export script. It is a fully modular PL/SQL system with:

- **Multi-application support** — configurable registry, not hardcoded
- **Encrypted credential storage** — GitHub tokens encrypted with AES-256-CBC at rest using `DBMS_CRYPTO`
- **Timestamped versioning** — every backup creates an immutable snapshot at `backups/app_{id}/{YYYYMMDD_HH24MISS}/f{id}.sql`
- **HTTP retry logic** — up to 3 attempts with 5-second back-off on transient failures
- **Structured logging** — crash-safe `PRAGMA AUTONOMOUS_TRANSACTION` logs to `apex_backup_log`
- **DBMS_SCHEDULER integration** — fully automated daily execution at 02:00 UTC
- **GitHub Actions CI/CD** — validates SQL syntax, scans for secrets, and audits backup artifacts on every push

---

## Enterprise Use Case

> **Scenario**: A government agency runs 15 Oracle APEX applications across 3 database instances. The security team requires daily versioned backups of all application source code stored in a Git repository with a full audit trail. The solutions team cannot use third-party tools, must encrypt all credentials at rest, and needs automated CI/CD validation.

This system solves exactly that problem.

---

## Architecture

```
DBMS_SCHEDULER (Daily 02:00 UTC)
         │
         ▼
apex_backup_runner.run_all_backups()
         │
         ├─── reads apex_backup_config (app registry)
         ├─── decrypts PAT from apex_backup_credentials (AES-256)
         │
         ▼
apex_github_backup.backup_application()   [per app, in loop]
         │
         ├─── apex_export.get_application()    → .sql export CLOB
         ├─── CLOB → BLOB → Base64
         ├─── GET /repos/.../contents/...      → existing SHA
         ├─── PUT /repos/.../contents/...      → push file (with retry)
         │
         ▼
apex_backup_logger                         → apex_backup_log table
         │
         ▼
GitHub Repository
backups/app_{id}/{YYYYMMDD_HH24MISS}/f{id}.sql
```

→ Full architecture diagram: [docs/architecture.md](docs/architecture.md)

---

## Project Structure

```
oracle-apex-github-backup-automation/
│
├── src/
│   ├── apex_backup_app_to_github.sql   Core backup package (apex_github_backup)
│   └── apex_backup_runner.sql          Multi-app runner + config/credentials tables
│
├── logging/
│   ├── table.sql                       apex_backup_log DDL
│   └── logger.sql                      apex_backup_logger package
│
├── scheduler/
│   └── job.sql                         DBMS_SCHEDULER job definitions
│
├── docs/
│   └── architecture.md                 Full system architecture documentation
│
├── .github/
│   └── workflows/
│       └── backup.yml                  GitHub Actions CI/CD pipeline
│
├── README.md
└── LICENSE                             Apache License 2.0
```

---

## Requirements

| Requirement | Minimum Version / Detail |
|---|---|
| Oracle Database | 19c+ |
| Oracle APEX | 19.1+ |
| Oracle ACL | Outbound access to `api.github.com` (port 443) |
| Oracle Wallet | DigiCert CA certificate for TLS |
| GitHub PAT | Personal Access Token with `repo` (or `contents: write`) scope |
| Privileges | `CREATE TABLE`, `CREATE PACKAGE`, `CREATE JOB`, `EXECUTE ON DBMS_CRYPTO` |

---

## Deployment

### Step 1 — Oracle Network Prerequisites

```sql
-- Grant network ACL to your schema
BEGIN
    DBMS_NETWORK_ACL_ADMIN.APPEND_HOST_ACE(
        host => 'api.github.com',
        ace  => xs$ace_type(
                    privilege_list => xs$name_list('connect', 'resolve'),
                    principal_name => 'YOUR_SCHEMA',
                    principal_type => xs_acl.ptype_db
                )
    );
    COMMIT;
END;
/
```

Configure Oracle Wallet for TLS per your DBA team. See: [docs/architecture.md](docs/architecture.md).

### Step 2 — Deploy SQL Objects (in order)

```bash
# Connect as schema owner (e.g., via SQLcl or SQL*Plus)
@logging/table.sql
@logging/logger.sql
@src/apex_backup_app_to_github.sql
@src/apex_backup_runner.sql
@scheduler/job.sql
```

### Step 3 — Register Applications

```sql
-- Add applications to the backup registry
INSERT INTO apex_backup_config (app_id, app_label, github_repo, github_branch, base_path, is_enabled)
VALUES (101, 'HR Portal', 'your-org/your-repo', 'main', 'backups', 'Y');

INSERT INTO apex_backup_config (app_id, app_label, github_repo, github_branch, base_path, is_enabled)
VALUES (200, 'Finance App', 'your-org/your-repo', 'main', 'backups', 'Y');

COMMIT;
```

### Step 4 — Store Encrypted Credentials

```sql
-- Your AES-256 key must be 32 bytes (64 hex characters).
-- Store this key in Oracle Wallet or a secrets manager — NEVER in source code.
DECLARE
    l_aes_key RAW(32) := HEXTORAW('YOUR_64_CHAR_HEX_KEY_HERE');
BEGIN
    apex_backup_runner.store_credential(
        p_github_repo => 'your-org/your-repo',
        p_plain_token => 'ghp_your_personal_access_token',
        p_key_raw     => l_aes_key
    );
END;
/
```

### Step 5 — Enable the Scheduler Job

```sql
-- Once tested manually, enable the daily job
BEGIN
    DBMS_SCHEDULER.ENABLE('APEX_BACKUP_DAILY_JOB');
END;
/
```

### Step 6 — Test Manually

```sql
-- Run all backups now (ad-hoc)
DECLARE
    l_aes_key RAW(32) := HEXTORAW('YOUR_64_CHAR_HEX_KEY_HERE');
BEGIN
    apex_backup_runner.run_all_backups(p_key_raw => l_aes_key);
END;
/

-- Check results
SELECT log_timestamp, app_id, status, http_status, message, run_duration_s
  FROM apex_backup_log
 ORDER BY log_timestamp DESC
 FETCH FIRST 20 ROWS ONLY;
```

---

## Versioning Strategy

Each backup is stored as an immutable snapshot:

```
backups/
└── app_101/
│   └── 20260416_020001/
│       └── f101.sql
│   └── 20260415_020003/
│       └── f101.sql
└── app_200/
    └── 20260416_020045/
        └── f200.sql
```

Every backup is a **new timestamped directory**. Files are never overwritten. The full Git history provides a complete audit trail.

---

## Monitoring

Query the log table for dashboards, SLA reporting, and failure alerting:

```sql
-- Last 7 days summary
SELECT TRUNC(log_timestamp, 'DD') AS backup_date,
       status,
       COUNT(*)                   AS count
  FROM apex_backup_log
 WHERE log_timestamp >= SYSDATE - 7
   AND app_id != 0   -- exclude runner summary rows
 GROUP BY TRUNC(log_timestamp, 'DD'), status
 ORDER BY 1 DESC, 2;

-- Recent failures
SELECT log_timestamp, app_id, app_alias, http_status, error_code, message
  FROM apex_backup_log
 WHERE status = 'FAILURE'
   AND log_timestamp >= SYSDATE - 1
 ORDER BY log_timestamp DESC;
```

---

## Security Design

| Control | Implementation |
|---|---|
| Token at rest | AES-256-CBC encrypted via `DBMS_CRYPTO` |
| Token in memory | Local `VARCHAR2` variable, never in any log |
| HTTP headers | `clear_request_headers()` after every request |
| Log table | Token parameter never accepted by logger |
| CI/CD scan | GitHub Actions scans for secret literals on every push |

---

## CI/CD Pipeline

The included [GitHub Actions workflow](.github/workflows/backup.yml) runs on:
- **Every push / PR** to `main` touching SQL files → lint, security scan
- **Daily at 02:30 UTC** → audit that backup artifacts exist in the repo
- **Manual dispatch** → ad-hoc backup trigger

Jobs include:
1. **Lint & Validate SQL** — structure, encoding, terminator markers
2. **Audit Backup Artifacts** — confirms recent `.sql` files exist in `backups/`
3. **Security & Compliance** — scans for hardcoded tokens, validates `AUTONOMOUS_TRANSACTION`, `DBMS_CRYPTO`, and `clear_request_headers`

---

## Author

**Malek Al-edresi**  
Oracle APEX & PL/SQL Architect

---

## License

Copyright 2026 Malek Al-edresi  
Licensed under the [Apache License 2.0](LICENSE).
