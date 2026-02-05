CREATE OR REPLACE PROCEDURE apex_backup_app_to_github (
    p_app_id           IN NUMBER,
    p_github_token     IN VARCHAR2,
    p_repo             IN VARCHAR2,
    p_branch           IN VARCHAR2 DEFAULT 'main',
    p_file_path        IN VARCHAR2 DEFAULT NULL
)
IS
/*
--------------------------------------------------------------------------------
PROPERTIES
--------------------------------------------------------------------------------
Procedure Name : apex_backup_app_to_github
Purpose        : Export an Oracle APEX application and upload it to a GitHub 
                 repository using the GitHub REST API.
Author         : Malek Al-edresi
Version        : 2.0
Date           : 2026-02-05

--------------------------------------------------------------------------------
PARAMETERS
--------------------------------------------------------------------------------
p_app_id       : The ID of the APEX application to export.
p_github_token : Personal Access Token (PAT) for GitHub authentication.
p_repo         : Repository path in 'owner/repo' format.
p_branch       : Target branch (default: 'main').
p_file_path    : Destination path in the repository. If null, a default path 
                 including the date will be generated.

--------------------------------------------------------------------------------
REQUIREMENTS
--------------------------------------------------------------------------------
- Oracle Database with APEX 19.1+ (uses apex_export and apex_web_service).
- GitHub Personal Access Token with 'repo' scope.
- Oracle ACLs configured for 'api.github.com'.
- Oracle Wallet configured for HTTPS requests.

--------------------------------------------------------------------------------
SECURITY NOTE
--------------------------------------------------------------------------------
The p_github_token is sensitive. This procedure ensures it is not logged. 
Never store clear-text tokens in tables or commit them to source control.
--------------------------------------------------------------------------------
*/

    -- Constants and Variables
    l_workspace_id     NUMBER;
    l_export_files     APEX_T_EXPORT_FILES;
    l_export_clob      CLOB;
    l_file_blob        BLOB;
    l_sha              VARCHAR2(200);
    l_response         CLOB;
    l_json_payload     CLOB;
    l_base64_content   CLOB;
    l_file_path        VARCHAR2(255);
    
    -- API Constants
    K_GITHUB_API_URL   CONSTANT VARCHAR2(255) := 'https://api.github.com/repos/';
    K_USER_AGENT       CONSTANT VARCHAR2(100) := 'Oracle-APEX-GitHub-Backup';

    -- Helper Function to Get File SHA
    FUNCTION get_github_sha(
        p_repo      IN VARCHAR2,
        p_path      IN VARCHAR2,
        p_token     IN VARCHAR2
    ) RETURN VARCHAR2 IS
        l_resp       CLOB;
        l_result_sha VARCHAR2(200);
    BEGIN
        apex_web_service.clear_request_headers;
        apex_web_service.set_request_headers(
            p_name_01  => 'Authorization',
            p_value_01 => 'token ' || p_token,
            p_name_02  => 'User-Agent',
            p_value_02 => K_USER_AGENT
        );

        l_resp := apex_web_service.make_rest_request(
            p_url         => K_GITHUB_API_URL || p_repo || '/contents/' || p_path,
            p_http_method => 'GET'
        );

        IF apex_web_service.g_status_code = 200 THEN
            l_result_sha := json_value(l_resp, '$.sha');
        END IF;

        RETURN l_result_sha;
    EXCEPTION
        WHEN OTHERS THEN
            RETURN NULL;
    END get_github_sha;

BEGIN
    -- 1. Instrumentation and Validation
    apex_debug.enter('apex_backup_app_to_github',
        'p_app_id', p_app_id,
        'p_repo', p_repo,
        'p_branch', p_branch
    );

    IF p_app_id IS NULL OR p_github_token IS NULL OR p_repo IS NULL THEN
        RAISE_APPLICATION_ERROR(-20001, 'Mandatory parameters p_app_id, p_github_token, and p_repo must not be null.');
    END IF;

    -- 2. Determine File Path
    l_file_path := NVL(p_file_path, 'backups/app_' || p_app_id || '_' || TO_CHAR(SYSDATE, 'YYYYMMDD') || '.sql');

    -- 3. Resolve Workspace
    BEGIN
        SELECT workspace_id
          INTO l_workspace_id
          FROM apex_applications
         WHERE application_id = p_app_id;
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(-20002, 'Application ID ' || p_app_id || ' not found.');
    END;

    -- 4. Export Application
    l_export_files := apex_export.get_application(
        p_application_id          => p_app_id,
        p_split                   => FALSE,
        p_with_date               => TRUE,
        p_with_ir_public_reports  => TRUE,
        p_with_ir_private_reports => TRUE
    );

    IF l_export_files.COUNT > 0 THEN
        l_export_clob := l_export_files(1).contents;
    ELSE
        RAISE_APPLICATION_ERROR(-20003, 'Export failed: No content returned for application ' || p_app_id);
    END IF;

    -- 5. Convert to Base64 (Required for GitHub API)
    l_file_blob      := apex_util.clob_to_blob(l_export_clob);
    l_base64_content := apex_web_service.blob2clobbase64(l_file_blob);

    -- 6. Check for Existing File (to get SHA for updates)
    l_sha := get_github_sha(p_repo, l_file_path, p_github_token);

    -- 7. Prepare JSON Payload
    apex_json.initialize_clob_output;
    apex_json.open_object;
    apex_json.write('message', 'Automated backup of APEX App ' || p_app_id || ' - ' || TO_CHAR(SYSDATE, 'YYYY-MM-DD HH24:MI:SS'));
    apex_json.write('content', l_base64_content);
    apex_json.write('branch',  p_branch);
    IF l_sha IS NOT NULL THEN
        apex_json.write('sha', l_sha);
    END IF;
    apex_json.close_object;
    
    l_json_payload := apex_json.get_clob_output;
    apex_json.free_output;

    -- 8. Execute GitHub REST Request
    apex_web_service.clear_request_headers;
    apex_web_service.set_request_headers(
        p_name_01  => 'Authorization',
        p_value_01 => 'token ' || p_github_token,
        p_name_02  => 'User-Agent',
        p_value_02 => K_USER_AGENT,
        p_name_03  => 'Content-Type',
        p_value_03 => 'application/json'
    );

    l_response := apex_web_service.make_rest_request(
        p_url         => K_GITHUB_API_URL || p_repo || '/contents/' || l_file_path,
        p_http_method => 'PUT',
        p_body        => l_json_payload
    );

    -- 9. Verify Success Result
    IF apex_web_service.g_status_code NOT IN (200, 201) THEN
        RAISE_APPLICATION_ERROR(-20004, 'GitHub API Error (' || apex_web_service.g_status_code || '): ' || l_response);
    END IF;

    apex_debug.info('Backup successful. File: ' || l_file_path);
    apex_debug.exit;

EXCEPTION
    WHEN OTHERS THEN
        apex_debug.error('Unexpected error in apex_backup_app_to_github: ' || SQLERRM);
        -- Re-set headers to clear token from memory
        apex_web_service.clear_request_headers;
        RAISE;
END apex_backup_app_to_github;
/
