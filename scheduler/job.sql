-- =============================================================================
-- FILE        : scheduler/job.sql
-- PROJECT     : Oracle APEX GitHub Backup Automation
-- AUTHOR      : Malek Al-edresi
-- VERSION     : 3.0
-- DATE        : 2026-04-16
-- DESCRIPTION : DBMS_SCHEDULER job definitions for:
--               1. Daily automated backup run (runs at 02:00 AM UTC daily)
--               2. Hourly health-check purge of old log rows (retention policy)
--
-- PREREQUISITES:
--               - All objects in logging/ and src/ must be compiled first.
--               - The executing schema must have CREATE JOB privilege.
--               - The AES key must be stored in a secure credential or Wallet;
--                 replace the placeholder key in the job action with a real
--                 retrieval method (e.g., DBMS_NETWORK_ACL, Oracle Wallet).
--
-- USAGE:
--               Run this script as the schema owner (e.g., APEX_OWNER).
--               The jobs will start on the next matching interval.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Drop existing jobs if re-deploying
-- -----------------------------------------------------------------------------
BEGIN
    DBMS_SCHEDULER.DROP_JOB(
        job_name   => 'APEX_BACKUP_DAILY_JOB',
        force      => TRUE
    );
EXCEPTION
    WHEN OTHERS THEN NULL;
END;
/

BEGIN
    DBMS_SCHEDULER.DROP_JOB(
        job_name   => 'APEX_BACKUP_LOG_PURGE_JOB',
        force      => TRUE
    );
EXCEPTION
    WHEN OTHERS THEN NULL;
END;
/

-- =============================================================================
-- JOB 1: Daily Backup — runs every day at 02:00 AM UTC
-- =============================================================================
BEGIN
    DBMS_SCHEDULER.CREATE_JOB(
        job_name        => 'APEX_BACKUP_DAILY_JOB',
        job_type        => 'PLSQL_BLOCK',
        job_action      =>
            'DECLARE
                /*
                 * SECURITY: Retrieve AES-256 key from your Oracle Wallet or
                 * a secrets manager.  Do NOT hardcode the key here.
                 * The example below assumes the key is stored in a wallet-
                 * backed database credential named APEX_BACKUP_AES_KEY.
                 *
                 * Replace the HEXTORAW() call with your actual key retrieval.
                 * A 32-byte (256-bit) key is required for AES-256.
                 */
                l_aes_key RAW(32) := HEXTORAW(
                    -- INSERT YOUR 64-CHAR HEX AES-256 KEY HERE
                    -- Example: sys_context(''USERENV'', ''CLIENT_IDENTIFIER'')
                    -- or retrieve from a secure credential table / Oracle Wallet
                    ''0000000000000000000000000000000000000000000000000000000000000000''
                );
            BEGIN
                apex_backup_runner.run_all_backups(p_key_raw => l_aes_key);
            END;',
        start_date      => SYSTIMESTAMP AT TIME ZONE 'UTC',
        repeat_interval => 'FREQ=DAILY; BYHOUR=2; BYMINUTE=0; BYSECOND=0',
        end_date        => NULL,
        enabled         => FALSE,    -- Enable after verifying configuration
        auto_drop       => FALSE,
        comments        => 'Daily Oracle APEX application backup to GitHub. Runs at 02:00 UTC.'
    );
END;
/

-- Enable the job (uncomment once AES key is correctly configured)
-- BEGIN
--     DBMS_SCHEDULER.ENABLE('APEX_BACKUP_DAILY_JOB');
-- END;
-- /

-- =============================================================================
-- JOB 2: Log Purge — removes log entries older than 90 days, runs daily 03:00
-- =============================================================================
BEGIN
    DBMS_SCHEDULER.CREATE_JOB(
        job_name        => 'APEX_BACKUP_LOG_PURGE_JOB',
        job_type        => 'PLSQL_BLOCK',
        job_action      =>
            'BEGIN
                DELETE FROM apex_backup_log
                 WHERE log_timestamp < SYSTIMESTAMP - INTERVAL ''90'' DAY;
                COMMIT;
            END;',
        start_date      => SYSTIMESTAMP AT TIME ZONE 'UTC',
        repeat_interval => 'FREQ=DAILY; BYHOUR=3; BYMINUTE=0; BYSECOND=0',
        end_date        => NULL,
        enabled         => TRUE,
        auto_drop       => FALSE,
        comments        => 'Purges apex_backup_log rows older than 90 days to manage table growth.'
    );
END;
/

-- =============================================================================
-- Verify jobs are registered
-- =============================================================================
-- SELECT job_name, job_type, state, enabled, repeat_interval, last_run_duration
--   FROM user_scheduler_jobs
--  WHERE job_name LIKE 'APEX_BACKUP%';
