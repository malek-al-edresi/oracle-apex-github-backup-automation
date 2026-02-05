# Usage Examples

This document provides various scenarios for using the `apex_backup_app_to_github` procedure.

## 1. Basic Manual Backup
Export an application and save it to the default location in the repository.

```sql
BEGIN
    apex_backup_app_to_github(
        p_app_id       => 101,
        p_github_token => 'ghp_YOUR_TOKEN_HERE',
        p_repo         => 'malek-al-edresi/apex-exports'
    );
END;
/
```

## 2. Backup to a Specific Branch and Path
Choose a developer branch and a custom folder structure.

```sql
BEGIN
    apex_backup_app_to_github(
        p_app_id       => 101,
        p_github_token => 'ghp_YOUR_TOKEN_HERE',
        p_repo         => 'malek-al-edresi/apex-exports',
        p_branch       => 'develop',
        p_file_path    => 'staging/crm_app_latest.sql'
    );
END;
/
```

## 3. Scheduled Daily Backups (DBMS_SCHEDULER)
Automate the backup process using the Oracle Scheduler.

```sql
BEGIN
    DBMS_SCHEDULER.create_job (
        job_name        => 'DAILY_APEX_BACKUP_GITHUB',
        job_type        => 'PLSQL_BLOCK',
        job_action      => 'BEGIN 
                               apex_backup_app_to_github(
                                   p_app_id => 101, 
                                   p_github_token => ''ghp_YOUR_TOKEN'', 
                                   p_repo => ''owner/repo''
                               ); 
                            END;',
        start_date      => SYSTIMESTAMP,
        repeat_interval => 'FREQ=DAILY; BYHOUR=1; BYMINUTE=0; BYSECOND=0',
        enabled         => TRUE,
        comments        => 'Automatic APEX application backup to GitHub'
    );
END;
/
```

## 4. Usage within an APEX Background Process
You can trigger a backup from within your APEX application using a Background Process or a simple Page Process.

```sql
-- Use APEX_COLLECTION or a Settings Table to store the repo path
BEGIN
    apex_backup_app_to_github(
        p_app_id       => :APP_ID,
        p_github_token => :G_GITHUB_TOKEN, -- Stored as an Application Item or secure preference
        p_repo         => 'my-org/project-backups'
    );
END;
```

## 5. Security Best Practice: Using a Wrapper
Create a wrapper procedure to avoid passing tokens in every call.

```sql
CREATE OR REPLACE PROCEDURE backup_my_apps AS
    l_token VARCHAR2(100) := 'ghp_SECURE_TOKEN_STAY_SAFE';
BEGIN
    -- Backup HR App
    apex_backup_app_to_github(101, l_token, 'my-org/hr-repo');
    -- Backup Finance App
    apex_backup_app_to_github(202, l_token, 'my-org/finance-repo');
END;
/
```
