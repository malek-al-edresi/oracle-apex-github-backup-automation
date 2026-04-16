-- =============================================================================
-- FILE        : logging/table.sql
-- PROJECT     : Oracle APEX GitHub Backup Automation
-- AUTHOR      : Malek Al-edresi
-- VERSION     : 3.0
-- DATE        : 2026-04-16
-- DESCRIPTION : DDL for the centralized backup execution log table.
--               This table captures every backup attempt (success/failure),
--               supports observability requirements, and serves as the audit
--               trail for the automated scheduler.
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Drop existing objects if running in a re-deploy context
-- -----------------------------------------------------------------------------
BEGIN
    EXECUTE IMMEDIATE 'DROP TABLE apex_backup_log CASCADE CONSTRAINTS PURGE';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -942 THEN
            RAISE;
        END IF;
END;
/

-- -----------------------------------------------------------------------------
-- Main log table
-- -----------------------------------------------------------------------------
CREATE TABLE apex_backup_log (
    log_id          NUMBER          GENERATED ALWAYS AS IDENTITY
                                    START WITH 1 INCREMENT BY 1,
    log_timestamp   TIMESTAMP       DEFAULT SYSTIMESTAMP NOT NULL,
    app_id          NUMBER          NOT NULL,
    app_alias       VARCHAR2(255),
    repo            VARCHAR2(500)   NOT NULL,
    branch          VARCHAR2(100)   NOT NULL,
    file_path       VARCHAR2(1000)  NOT NULL,
    status          VARCHAR2(10)    NOT NULL
                                    CONSTRAINT chk_backup_log_status
                                        CHECK (status IN ('SUCCESS', 'FAILURE', 'RETRY')),
    http_status     NUMBER,
    attempt_number  NUMBER          DEFAULT 1 NOT NULL,
    message         VARCHAR2(4000),
    error_code      VARCHAR2(100),
    run_duration_s  NUMBER,
    CONSTRAINT pk_apex_backup_log PRIMARY KEY (log_id)
);

-- -----------------------------------------------------------------------------
-- Index: support fast queries by timestamp and status for dashboards / reports
-- -----------------------------------------------------------------------------
CREATE INDEX idx_backup_log_ts       ON apex_backup_log (log_timestamp DESC);
CREATE INDEX idx_backup_log_app      ON apex_backup_log (app_id, status);
CREATE INDEX idx_backup_log_status   ON apex_backup_log (status, log_timestamp DESC);

-- -----------------------------------------------------------------------------
-- Table and column comments
-- -----------------------------------------------------------------------------
COMMENT ON TABLE  apex_backup_log                  IS 'Audit log for all Oracle APEX application backup executions.';
COMMENT ON COLUMN apex_backup_log.log_id           IS 'Surrogate primary key, auto-generated.';
COMMENT ON COLUMN apex_backup_log.log_timestamp    IS 'Wall-clock time (with TZ) when the log entry was written.';
COMMENT ON COLUMN apex_backup_log.app_id           IS 'Oracle APEX application ID that was backed up.';
COMMENT ON COLUMN apex_backup_log.app_alias        IS 'APEX application alias at time of backup.';
COMMENT ON COLUMN apex_backup_log.repo             IS 'GitHub repository in owner/repo format.';
COMMENT ON COLUMN apex_backup_log.branch           IS 'Target Git branch for the backup file.';
COMMENT ON COLUMN apex_backup_log.file_path        IS 'Full path inside the repository where the file was pushed.';
COMMENT ON COLUMN apex_backup_log.status           IS 'Execution outcome: SUCCESS, FAILURE, or RETRY.';
COMMENT ON COLUMN apex_backup_log.http_status      IS 'HTTP status code returned by the GitHub API.';
COMMENT ON COLUMN apex_backup_log.attempt_number   IS 'The retry attempt number (1 = first try, 2+ = retries).';
COMMENT ON COLUMN apex_backup_log.message          IS 'Human-readable outcome message or truncated error text.';
COMMENT ON COLUMN apex_backup_log.error_code       IS 'SQLCODE or application error code if status = FAILURE.';
COMMENT ON COLUMN apex_backup_log.run_duration_s   IS 'Total execution time in seconds for this attempt.';

-- -----------------------------------------------------------------------------
-- Grant SELECT to APEX schema so dashboard reports can read logs
-- (Adjust grantee to match your environment's APEX public schema)
-- -----------------------------------------------------------------------------
-- GRANT SELECT ON apex_backup_log TO APEX_PUBLIC_USER;

COMMIT;
/
