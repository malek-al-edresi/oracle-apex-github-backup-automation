-- =============================================================================
-- FILE        : logging/logger.sql
-- PROJECT     : Oracle APEX GitHub Backup Automation
-- AUTHOR      : Malek Al-edresi
-- VERSION     : 3.0
-- DATE        : 2026-04-16
-- DESCRIPTION : Package providing structured logging to the apex_backup_log
--               table.  All procedures execute with PRAGMA AUTONOMOUS_TRANSACTION
--               so log entries are committed immediately, even when the calling
--               transaction rolls back (critical for failure capture).
--
-- SECURITY NOTE: This package NEVER logs GitHub tokens or authorization
--               headers.  Callers must strip sensitive data before passing
--               message text.
-- =============================================================================

-- =============================================================================
-- PACKAGE SPECIFICATION
-- =============================================================================
CREATE OR REPLACE PACKAGE apex_backup_logger AS

    /**
     * Write a SUCCESS entry to the backup log.
     *
     * @param p_app_id         APEX application ID
     * @param p_app_alias      APEX application alias (optional)
     * @param p_repo           GitHub repo in owner/repo format
     * @param p_branch         Target branch
     * @param p_file_path      Full file path written to GitHub
     * @param p_http_status    HTTP response code from GitHub API
     * @param p_attempt        Retry attempt number
     * @param p_message        Optional human-readable message
     * @param p_duration_s     Execution time in seconds
     */
    PROCEDURE log_success (
        p_app_id       IN NUMBER,
        p_app_alias    IN VARCHAR2  DEFAULT NULL,
        p_repo         IN VARCHAR2,
        p_branch       IN VARCHAR2,
        p_file_path    IN VARCHAR2,
        p_http_status  IN NUMBER    DEFAULT NULL,
        p_attempt      IN NUMBER    DEFAULT 1,
        p_message      IN VARCHAR2  DEFAULT NULL,
        p_duration_s   IN NUMBER    DEFAULT NULL
    );

    /**
     * Write a FAILURE entry to the backup log.
     *
     * @param p_app_id         APEX application ID
     * @param p_app_alias      APEX application alias (optional)
     * @param p_repo           GitHub repo in owner/repo format
     * @param p_branch         Target branch
     * @param p_file_path      Full file path attempted
     * @param p_http_status    HTTP response code (if available)
     * @param p_attempt        Retry attempt number
     * @param p_error_message  Error description (SQLERRM or API response)
     * @param p_error_code     SQLCODE or application error code
     * @param p_duration_s     Execution time in seconds
     */
    PROCEDURE log_failure (
        p_app_id        IN NUMBER,
        p_app_alias     IN VARCHAR2  DEFAULT NULL,
        p_repo          IN VARCHAR2,
        p_branch        IN VARCHAR2,
        p_file_path     IN VARCHAR2,
        p_http_status   IN NUMBER    DEFAULT NULL,
        p_attempt       IN NUMBER    DEFAULT 1,
        p_error_message IN VARCHAR2  DEFAULT NULL,
        p_error_code    IN VARCHAR2  DEFAULT NULL,
        p_duration_s    IN NUMBER    DEFAULT NULL
    );

    /**
     * Write a RETRY entry to the backup log.
     *
     * @param p_app_id         APEX application ID
     * @param p_app_alias      APEX application alias (optional)
     * @param p_repo           GitHub repo in owner/repo format
     * @param p_branch         Target branch
     * @param p_file_path      Full file path attempted
     * @param p_http_status    HTTP response code (if available)
     * @param p_attempt        Current retry attempt number
     * @param p_message        Retry reason / message
     */
    PROCEDURE log_retry (
        p_app_id       IN NUMBER,
        p_app_alias    IN VARCHAR2  DEFAULT NULL,
        p_repo         IN VARCHAR2,
        p_branch       IN VARCHAR2,
        p_file_path    IN VARCHAR2,
        p_http_status  IN NUMBER    DEFAULT NULL,
        p_attempt      IN NUMBER,
        p_message      IN VARCHAR2  DEFAULT NULL
    );

END apex_backup_logger;
/


-- =============================================================================
-- PACKAGE BODY
-- =============================================================================
CREATE OR REPLACE PACKAGE BODY apex_backup_logger AS

    -- -------------------------------------------------------------------------
    -- Private helper: insert a single log row.
    -- PRAGMA AUTONOMOUS_TRANSACTION ensures the INSERT is committed even if
    -- the outer transaction fails or rolls back.
    -- -------------------------------------------------------------------------
    PROCEDURE write_log (
        p_app_id        IN NUMBER,
        p_app_alias     IN VARCHAR2,
        p_repo          IN VARCHAR2,
        p_branch        IN VARCHAR2,
        p_file_path     IN VARCHAR2,
        p_status        IN VARCHAR2,
        p_http_status   IN NUMBER,
        p_attempt       IN NUMBER,
        p_message       IN VARCHAR2,
        p_error_code    IN VARCHAR2,
        p_duration_s    IN NUMBER
    ) IS
        PRAGMA AUTONOMOUS_TRANSACTION;
    BEGIN
        INSERT INTO apex_backup_log (
            log_timestamp,
            app_id,
            app_alias,
            repo,
            branch,
            file_path,
            status,
            http_status,
            attempt_number,
            message,
            error_code,
            run_duration_s
        ) VALUES (
            SYSTIMESTAMP,
            p_app_id,
            p_app_alias,
            p_repo,
            p_branch,
            p_file_path,
            p_status,
            p_http_status,
            p_attempt,
            SUBSTR(p_message, 1, 4000),
            p_error_code,
            p_duration_s
        );
        COMMIT;
    EXCEPTION
        WHEN OTHERS THEN
            -- Last-resort: if logging itself fails, rollback and surface to caller
            ROLLBACK;
            RAISE;
    END write_log;

    -- -------------------------------------------------------------------------
    -- Public: log_success
    -- -------------------------------------------------------------------------
    PROCEDURE log_success (
        p_app_id       IN NUMBER,
        p_app_alias    IN VARCHAR2  DEFAULT NULL,
        p_repo         IN VARCHAR2,
        p_branch       IN VARCHAR2,
        p_file_path    IN VARCHAR2,
        p_http_status  IN NUMBER    DEFAULT NULL,
        p_attempt      IN NUMBER    DEFAULT 1,
        p_message      IN VARCHAR2  DEFAULT NULL,
        p_duration_s   IN NUMBER    DEFAULT NULL
    ) IS
    BEGIN
        write_log(
            p_app_id      => p_app_id,
            p_app_alias   => p_app_alias,
            p_repo        => p_repo,
            p_branch      => p_branch,
            p_file_path   => p_file_path,
            p_status      => 'SUCCESS',
            p_http_status => p_http_status,
            p_attempt     => p_attempt,
            p_message     => NVL(p_message, 'Backup completed successfully.'),
            p_error_code  => NULL,
            p_duration_s  => p_duration_s
        );
    END log_success;

    -- -------------------------------------------------------------------------
    -- Public: log_failure
    -- -------------------------------------------------------------------------
    PROCEDURE log_failure (
        p_app_id        IN NUMBER,
        p_app_alias     IN VARCHAR2  DEFAULT NULL,
        p_repo          IN VARCHAR2,
        p_branch        IN VARCHAR2,
        p_file_path     IN VARCHAR2,
        p_http_status   IN NUMBER    DEFAULT NULL,
        p_attempt       IN NUMBER    DEFAULT 1,
        p_error_message IN VARCHAR2  DEFAULT NULL,
        p_error_code    IN VARCHAR2  DEFAULT NULL,
        p_duration_s    IN NUMBER    DEFAULT NULL
    ) IS
    BEGIN
        write_log(
            p_app_id      => p_app_id,
            p_app_alias   => p_app_alias,
            p_repo        => p_repo,
            p_branch      => p_branch,
            p_file_path   => p_file_path,
            p_status      => 'FAILURE',
            p_http_status => p_http_status,
            p_attempt     => p_attempt,
            p_message     => p_error_message,
            p_error_code  => p_error_code,
            p_duration_s  => p_duration_s
        );
    END log_failure;

    -- -------------------------------------------------------------------------
    -- Public: log_retry
    -- -------------------------------------------------------------------------
    PROCEDURE log_retry (
        p_app_id       IN NUMBER,
        p_app_alias    IN VARCHAR2  DEFAULT NULL,
        p_repo         IN VARCHAR2,
        p_branch       IN VARCHAR2,
        p_file_path    IN VARCHAR2,
        p_http_status  IN NUMBER    DEFAULT NULL,
        p_attempt      IN NUMBER,
        p_message      IN VARCHAR2  DEFAULT NULL
    ) IS
    BEGIN
        write_log(
            p_app_id      => p_app_id,
            p_app_alias   => p_app_alias,
            p_repo        => p_repo,
            p_branch      => p_branch,
            p_file_path   => p_file_path,
            p_status      => 'RETRY',
            p_http_status => p_http_status,
            p_attempt     => p_attempt,
            p_message     => NVL(p_message, 'Retrying backup attempt ' || p_attempt),
            p_error_code  => NULL,
            p_duration_s  => NULL
        );
    END log_retry;

END apex_backup_logger;
/
