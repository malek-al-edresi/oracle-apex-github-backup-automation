-- =============================================================================
-- FILE        : src/apex_backup_app_to_github.sql
-- PROJECT     : Oracle APEX GitHub Backup Automation
-- AUTHOR      : Malek Al-edresi
-- VERSION     : 3.0
-- DATE        : 2026-04-16
-- DESCRIPTION : Core package encapsulating:
--               - APEX application export
--               - Base64 encoding for GitHub API payload
--               - SHA retrieval for idempotent PUT (create or update)
--               - HTTP retry logic (up to 3 attempts with back-off)
--               - Structured logging via apex_backup_logger
--               - Security: token never written to any log or table
--
-- DEPENDENCIES:
--               - logging/table.sql   (apex_backup_log)
--               - logging/logger.sql  (apex_backup_logger)
--
-- REQUIREMENTS:
--               - Oracle Database 19c+
--               - Oracle APEX 19.1+
--               - ACL grant: DBMS_NETWORK_ACL_ADMIN.APPEND_HOST_ACE for api.github.com
--               - Oracle Wallet with DigiCert CA cert for TLS to api.github.com
--               - GitHub PAT stored in a secure credentials table (not hardcoded)
-- =============================================================================

-- =============================================================================
-- PACKAGE SPECIFICATION
-- =============================================================================
CREATE OR REPLACE PACKAGE apex_github_backup AS

    -- -------------------------------------------------------------------------
    -- Configuration constants exposed so callers can reference them.
    -- -------------------------------------------------------------------------
    K_MAX_RETRIES    CONSTANT PLS_INTEGER := 3;
    K_RETRY_WAIT_S  CONSTANT PLS_INTEGER := 5;   -- seconds between retries

    /**
     * Export a single APEX application and push it to GitHub.
     *
     * @param p_app_id         APEX application ID to back up
     * @param p_github_token   GitHub Personal Access Token (PAT).
     *                         SECURITY: Never stored in logs or tables.
     * @param p_repo           Repository path: 'owner/repo-name'
     * @param p_branch         Target branch (default: 'main')
     * @param p_base_path      Base folder inside the repo (default: 'backups')
     *
     * @raises APEX_GITHUB_BACKUP_ERR  (-20100 range) on unrecoverable failures
     */
    PROCEDURE backup_application (
        p_app_id        IN NUMBER,
        p_github_token  IN VARCHAR2,
        p_repo          IN VARCHAR2,
        p_branch        IN VARCHAR2  DEFAULT 'main',
        p_base_path     IN VARCHAR2  DEFAULT 'backups'
    );

END apex_github_backup;
/


-- =============================================================================
-- PACKAGE BODY
-- =============================================================================
CREATE OR REPLACE PACKAGE BODY apex_github_backup AS

    -- =========================================================================
    -- Module-level constants
    -- =========================================================================
    K_GITHUB_CONTENTS_URL CONSTANT VARCHAR2(255) :=
        'https://api.github.com/repos/';
    K_USER_AGENT          CONSTANT VARCHAR2(100) :=
        'Oracle-APEX-GitHub-Backup/3.0';
    K_CONTENT_TYPE        CONSTANT VARCHAR2(50)  :=
        'application/json';

    -- =========================================================================
    -- Private: build_versioned_path
    -- Returns: backups/app_<id>/<YYYYMMDD_HH24MISS>/f<id>.sql
    -- =========================================================================
    FUNCTION build_versioned_path (
        p_app_id    IN NUMBER,
        p_base_path IN VARCHAR2
    ) RETURN VARCHAR2 IS
    BEGIN
        RETURN
            RTRIM(p_base_path, '/') || '/' ||
            'app_' || TO_CHAR(p_app_id) || '/' ||
            TO_CHAR(SYSTIMESTAMP, 'YYYYMMDD_HH24MISS') || '/' ||
            'f' || TO_CHAR(p_app_id) || '.sql';
    END build_versioned_path;

    -- =========================================================================
    -- Private: get_app_alias
    -- Returns APEX application alias or NULL if not found.
    -- =========================================================================
    FUNCTION get_app_alias (p_app_id IN NUMBER) RETURN VARCHAR2 IS
        l_alias VARCHAR2(255);
    BEGIN
        SELECT alias
          INTO l_alias
          FROM apex_applications
         WHERE application_id = p_app_id;
        RETURN l_alias;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN RETURN NULL;
        WHEN OTHERS        THEN RETURN NULL;
    END get_app_alias;

    -- =========================================================================
    -- Private: set_auth_headers
    -- Sets required HTTP headers for GitHub API.
    -- SECURITY: token is applied to in-memory HTTP context only.
    -- =========================================================================
    PROCEDURE set_auth_headers (p_token IN VARCHAR2) IS
    BEGIN
        apex_web_service.clear_request_headers;
        apex_web_service.set_request_headers(
            p_name_01  => 'Authorization',
            p_value_01 => 'token ' || p_token,
            p_name_02  => 'User-Agent',
            p_value_02 => K_USER_AGENT,
            p_name_03  => 'Accept',
            p_value_03 => 'application/vnd.github+json'
        );
    END set_auth_headers;

    -- =========================================================================
    -- Private: get_github_sha
    -- Retrieves the current SHA of a file in GitHub (needed for PUT updates).
    -- Returns NULL if the file does not exist yet (new file creation).
    -- =========================================================================
    FUNCTION get_github_sha (
        p_repo  IN VARCHAR2,
        p_path  IN VARCHAR2,
        p_token IN VARCHAR2
    ) RETURN VARCHAR2 IS
        l_url      VARCHAR2(2000);
        l_response CLOB;
        l_sha      VARCHAR2(200);
    BEGIN
        l_url := K_GITHUB_CONTENTS_URL || p_repo || '/contents/' || p_path;

        set_auth_headers(p_token);

        l_response := apex_web_service.make_rest_request(
            p_url         => l_url,
            p_http_method => 'GET'
        );

        apex_web_service.clear_request_headers;

        IF apex_web_service.g_status_code = 200 THEN
            l_sha := json_value(l_response, '$.sha');
        END IF;

        RETURN l_sha;
    EXCEPTION
        WHEN OTHERS THEN
            apex_web_service.clear_request_headers;
            RETURN NULL;
    END get_github_sha;

    -- =========================================================================
    -- Private: push_to_github
    -- Executes the GitHub Contents API PUT with retry logic.
    -- Returns final HTTP status code.
    -- Raises an application error if all retries are exhausted.
    -- =========================================================================
    FUNCTION push_to_github (
        p_repo          IN VARCHAR2,
        p_file_path     IN VARCHAR2,
        p_branch        IN VARCHAR2,
        p_token         IN VARCHAR2,
        p_content_b64   IN CLOB,
        p_sha           IN VARCHAR2,
        p_app_id        IN NUMBER,
        p_app_alias     IN VARCHAR2
    ) RETURN NUMBER IS
        l_url          VARCHAR2(2000);
        l_payload      CLOB;
        l_response     CLOB;
        l_http_status  NUMBER;
        l_attempt      PLS_INTEGER := 0;
        l_commit_msg   VARCHAR2(500);
    BEGIN
        l_url        := K_GITHUB_CONTENTS_URL || p_repo || '/contents/' || p_file_path;
        l_commit_msg := 'chore(backup): APEX app ' || p_app_id
                        || ' snapshot ' || TO_CHAR(SYSTIMESTAMP, 'YYYY-MM-DD HH24:MI:SS TZR');

        LOOP
            l_attempt := l_attempt + 1;

            -- Log retry status (not for first attempt)
            IF l_attempt > 1 THEN
                apex_backup_logger.log_retry(
                    p_app_id      => p_app_id,
                    p_app_alias   => p_app_alias,
                    p_repo        => p_repo,
                    p_branch      => p_branch,
                    p_file_path   => p_file_path,
                    p_http_status => l_http_status,
                    p_attempt     => l_attempt,
                    p_message     => 'HTTP ' || l_http_status
                                     || ' — retrying attempt ' || l_attempt
                );
                -- Back-off: wait before retry
                DBMS_LOCK.SLEEP(K_RETRY_WAIT_S);
            END IF;

            -- Build JSON payload
            apex_json.initialize_clob_output;
            apex_json.open_object;
            apex_json.write('message', l_commit_msg);
            apex_json.write('content', p_content_b64);
            apex_json.write('branch',  p_branch);
            IF p_sha IS NOT NULL THEN
                apex_json.write('sha', p_sha);
            END IF;
            apex_json.close_object;
            l_payload := apex_json.get_clob_output;
            apex_json.free_output;

            -- Set headers and PUT
            set_auth_headers(p_token);
            apex_web_service.set_request_headers(
                p_name_01  => 'Content-Type',
                p_value_01 => K_CONTENT_TYPE
            );

            l_response    := apex_web_service.make_rest_request(
                p_url         => l_url,
                p_http_method => 'PUT',
                p_body        => l_payload
            );
            l_http_status := apex_web_service.g_status_code;

            -- Always clear headers immediately after request
            apex_web_service.clear_request_headers;

            -- Success: GitHub returns 200 (update) or 201 (create)
            EXIT WHEN l_http_status IN (200, 201);

            -- 422 Unprocessable: retrying won't help (bad payload / conflict)
            IF l_http_status = 422 THEN
                RAISE_APPLICATION_ERROR(
                    -20103,
                    'GitHub API 422 Unprocessable Entity — file conflict or bad SHA. '
                    || SUBSTR(l_response, 1, 500)
                );
            END IF;

            -- Exit retry loop if max attempts reached
            IF l_attempt >= K_MAX_RETRIES THEN
                RAISE_APPLICATION_ERROR(
                    -20104,
                    'GitHub API error after ' || K_MAX_RETRIES
                    || ' attempts. Last HTTP status: ' || l_http_status
                    || '. Response: ' || SUBSTR(l_response, 1, 500)
                );
            END IF;

        END LOOP;

        RETURN l_http_status;

    END push_to_github;

    -- =========================================================================
    -- Public: backup_application
    -- =========================================================================
    PROCEDURE backup_application (
        p_app_id        IN NUMBER,
        p_github_token  IN VARCHAR2,
        p_repo          IN VARCHAR2,
        p_branch        IN VARCHAR2  DEFAULT 'main',
        p_base_path     IN VARCHAR2  DEFAULT 'backups'
    ) IS
        l_start_ts      TIMESTAMP     := SYSTIMESTAMP;
        l_workspace_id  NUMBER;
        l_app_alias     VARCHAR2(255);
        l_export_files  APEX_T_EXPORT_FILES;
        l_export_clob   CLOB;
        l_file_blob     BLOB;
        l_content_b64   CLOB;
        l_sha           VARCHAR2(200);
        l_file_path     VARCHAR2(1000);
        l_http_status   NUMBER;
        l_duration_s    NUMBER;
    BEGIN
        -- ----------------------------------------------------------------
        -- 1. Input validation
        -- ----------------------------------------------------------------
        IF p_app_id IS NULL THEN
            RAISE_APPLICATION_ERROR(-20100, 'p_app_id must not be null.');
        END IF;
        IF p_github_token IS NULL THEN
            RAISE_APPLICATION_ERROR(-20101, 'p_github_token must not be null.');
        END IF;
        IF p_repo IS NULL THEN
            RAISE_APPLICATION_ERROR(-20102, 'p_repo must not be null.');
        END IF;

        -- ----------------------------------------------------------------
        -- 2. Resolve app metadata
        -- ----------------------------------------------------------------
        BEGIN
            SELECT workspace_id
              INTO l_workspace_id
              FROM apex_applications
             WHERE application_id = p_app_id;
        EXCEPTION
            WHEN NO_DATA_FOUND THEN
                RAISE_APPLICATION_ERROR(
                    -20105,
                    'APEX application ' || p_app_id || ' does not exist.'
                );
        END;

        l_app_alias := get_app_alias(p_app_id);

        -- ----------------------------------------------------------------
        -- 3. Build versioned file path: backups/app_<id>/<ts>/f<id>.sql
        -- ----------------------------------------------------------------
        l_file_path := build_versioned_path(p_app_id, p_base_path);

        -- ----------------------------------------------------------------
        -- 4. Export application
        -- ----------------------------------------------------------------
        apex_util.set_workspace(
            p_workspace => (
                SELECT workspace
                  FROM apex_workspaces
                 WHERE workspace_id = l_workspace_id
            )
        );

        l_export_files := apex_export.get_application(
            p_application_id          => p_app_id,
            p_split                   => FALSE,
            p_with_date               => TRUE,
            p_with_ir_public_reports  => TRUE,
            p_with_ir_private_reports => TRUE
        );

        IF l_export_files.COUNT = 0
            OR l_export_files(1).contents IS NULL
        THEN
            RAISE_APPLICATION_ERROR(
                -20106,
                'Export produced no content for application ' || p_app_id || '.'
            );
        END IF;

        l_export_clob := l_export_files(1).contents;

        -- ----------------------------------------------------------------
        -- 5. Encode to Base64 (GitHub API requires base64 content)
        -- ----------------------------------------------------------------
        l_file_blob   := apex_util.clob_to_blob(l_export_clob);
        l_content_b64 := apex_web_service.blob2clobbase64(l_file_blob);

        -- ----------------------------------------------------------------
        -- 6. Retrieve existing file SHA (enables idempotent update vs create)
        -- ----------------------------------------------------------------
        l_sha := get_github_sha(p_repo, l_file_path, p_github_token);

        -- ----------------------------------------------------------------
        -- 7. Push to GitHub with retry logic
        -- ----------------------------------------------------------------
        l_http_status := push_to_github(
            p_repo        => p_repo,
            p_file_path   => l_file_path,
            p_branch      => p_branch,
            p_token       => p_github_token,
            p_content_b64 => l_content_b64,
            p_sha         => l_sha,
            p_app_id      => p_app_id,
            p_app_alias   => l_app_alias
        );

        -- ----------------------------------------------------------------
        -- 8. Log success
        -- ----------------------------------------------------------------
        l_duration_s := ROUND(
            (CAST(SYSTIMESTAMP AS DATE) - CAST(l_start_ts AS DATE)) * 86400,
            2
        );

        apex_backup_logger.log_success(
            p_app_id      => p_app_id,
            p_app_alias   => l_app_alias,
            p_repo        => p_repo,
            p_branch      => p_branch,
            p_file_path   => l_file_path,
            p_http_status => l_http_status,
            p_message     => 'Backup committed: ' || l_file_path,
            p_duration_s  => l_duration_s
        );

    EXCEPTION
        WHEN OTHERS THEN
            -- Ensure headers are always cleared on any failure path
            apex_web_service.clear_request_headers;

            l_duration_s := ROUND(
                (CAST(SYSTIMESTAMP AS DATE) - CAST(l_start_ts AS DATE)) * 86400,
                2
            );

            apex_backup_logger.log_failure(
                p_app_id        => p_app_id,
                p_app_alias     => l_app_alias,
                p_repo          => p_repo,
                p_branch        => NVL(p_branch, 'main'),
                p_file_path     => NVL(l_file_path, 'UNKNOWN'),
                p_error_message => SUBSTR(SQLERRM, 1, 4000),
                p_error_code    => TO_CHAR(SQLCODE),
                p_duration_s    => l_duration_s
            );

            RAISE;
    END backup_application;

END apex_github_backup;
/
