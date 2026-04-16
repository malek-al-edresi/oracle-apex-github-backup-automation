-- =============================================================================
-- FILE        : src/apex_backup_runner.sql
-- PROJECT     : Oracle APEX GitHub Backup Automation
-- AUTHOR      : Malek Al-edresi
-- VERSION     : 3.0
-- DATE        : 2026-04-16
-- DESCRIPTION : Multi-application backup runner package.
--               Reads target applications from the apex_backup_config table
--               (configurable, not hardcoded) and iterates over each one,
--               calling apex_github_backup.backup_application.
--               This is the entry point called by the DBMS_SCHEDULER job.
--
-- DEPLOYMENT ORDER:
--               1. logging/table.sql
--               2. logging/logger.sql
--               3. src/apex_backup_app_to_github.sql   (apex_github_backup pkg)
--               4. src/apex_backup_runner.sql          (this file)
--               5. scheduler/job.sql
-- =============================================================================

-- =============================================================================
-- Configuration table — stores the list of apps to back up
-- =============================================================================
BEGIN
    EXECUTE IMMEDIATE 'DROP TABLE apex_backup_config CASCADE CONSTRAINTS PURGE';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -942 THEN RAISE; END IF;
END;
/

CREATE TABLE apex_backup_config (
    config_id       NUMBER          GENERATED ALWAYS AS IDENTITY
                                    START WITH 1 INCREMENT BY 1,
    app_id          NUMBER          NOT NULL,
    app_label       VARCHAR2(255),
    github_repo     VARCHAR2(500)   NOT NULL,
    github_branch   VARCHAR2(100)   DEFAULT 'main'  NOT NULL,
    base_path       VARCHAR2(500)   DEFAULT 'backups' NOT NULL,
    is_enabled      CHAR(1)         DEFAULT 'Y' NOT NULL
                                    CONSTRAINT chk_backup_cfg_enabled
                                        CHECK (is_enabled IN ('Y', 'N')),
    created_at      TIMESTAMP       DEFAULT SYSTIMESTAMP NOT NULL,
    updated_at      TIMESTAMP       DEFAULT SYSTIMESTAMP NOT NULL,
    CONSTRAINT pk_apex_backup_config PRIMARY KEY (config_id),
    CONSTRAINT uq_apex_backup_config_app    UNIQUE (app_id, github_repo)
);

COMMENT ON TABLE  apex_backup_config              IS 'Configuration registry for APEX applications that should be backed up to GitHub.';
COMMENT ON COLUMN apex_backup_config.app_id       IS 'Oracle APEX application ID.';
COMMENT ON COLUMN apex_backup_config.app_label    IS 'Human-readable label for this backup target.';
COMMENT ON COLUMN apex_backup_config.github_repo  IS 'Target GitHub repository in owner/repo format.';
COMMENT ON COLUMN apex_backup_config.github_branch IS 'Target Git branch for the backup commit.';
COMMENT ON COLUMN apex_backup_config.base_path    IS 'Base folder inside the repository for backup files.';
COMMENT ON COLUMN apex_backup_config.is_enabled   IS 'Y = include in automated run; N = skip.';

-- =============================================================================
-- Credentials table — stores encrypted GitHub token per repository target
-- =============================================================================
BEGIN
    EXECUTE IMMEDIATE 'DROP TABLE apex_backup_credentials CASCADE CONSTRAINTS PURGE';
EXCEPTION
    WHEN OTHERS THEN
        IF SQLCODE != -942 THEN RAISE; END IF;
END;
/

CREATE TABLE apex_backup_credentials (
    cred_id         NUMBER          GENERATED ALWAYS AS IDENTITY
                                    START WITH 1 INCREMENT BY 1,
    github_repo     VARCHAR2(500)   NOT NULL,
    token_encrypted RAW(2000)       NOT NULL,
    key_name        VARCHAR2(100)   DEFAULT 'APEX_BACKUP_KEY' NOT NULL,
    created_at      TIMESTAMP       DEFAULT SYSTIMESTAMP NOT NULL,
    updated_at      TIMESTAMP       DEFAULT SYSTIMESTAMP NOT NULL,
    CONSTRAINT pk_apex_backup_cred PRIMARY KEY (cred_id),
    CONSTRAINT uq_apex_backup_cred_repo  UNIQUE (github_repo)
);

COMMENT ON TABLE  apex_backup_credentials                IS 'Stores AES-256 encrypted GitHub PAT per repository. Decrypted at runtime using DBMS_CRYPTO.';
COMMENT ON COLUMN apex_backup_credentials.token_encrypted IS 'AES-256-CBC encrypted GitHub PAT (never stored in plaintext).';
COMMENT ON COLUMN apex_backup_credentials.key_name        IS 'Oracle Wallet or DBMS_CRYPTO key alias used for encryption.';

-- =============================================================================
-- PACKAGE SPECIFICATION
-- =============================================================================
CREATE OR REPLACE PACKAGE apex_backup_runner AS

    /**
     * Store an encrypted GitHub PAT for a repository target.
     * Call this once during initial setup for each repository.
     *
     * @param p_github_repo   Repository in 'owner/repo' format
     * @param p_plain_token   Plain-text GitHub PAT (stored encrypted, never logged)
     * @param p_key_raw       32-byte raw AES key (store in Oracle Wallet)
     */
    PROCEDURE store_credential (
        p_github_repo IN VARCHAR2,
        p_plain_token IN VARCHAR2,
        p_key_raw     IN RAW
    );

    /**
     * Execute backups for all enabled configurations.
     * Called by the DBMS_SCHEDULER job.
     *
     * @param p_key_raw  32-byte raw AES key to decrypt stored PATs.
     *                   Pass from a secure credential store, never hardcode.
     */
    PROCEDURE run_all_backups (p_key_raw IN RAW);

    /**
     * Execute backup for a single application by config ID.
     * Useful for ad-hoc runs or re-runs of a specific app.
     *
     * @param p_config_id  Row ID in apex_backup_config
     * @param p_key_raw    32-byte raw AES key
     */
    PROCEDURE run_single_backup (
        p_config_id IN NUMBER,
        p_key_raw   IN RAW
    );

END apex_backup_runner;
/


-- =============================================================================
-- PACKAGE BODY
-- =============================================================================
CREATE OR REPLACE PACKAGE BODY apex_backup_runner AS

    -- =========================================================================
    -- Private: decrypt_token
    -- Decrypts stored RAW token using DBMS_CRYPTO AES256-CBC.
    -- IV is stored as the first 16 bytes of the stored raw value.
    -- =========================================================================
    FUNCTION decrypt_token (
        p_encrypted IN RAW,
        p_key_raw   IN RAW
    ) RETURN VARCHAR2 IS
        l_iv        RAW(16)  := UTL_RAW.SUBSTR(p_encrypted, 1, 16);
        l_ciphertext RAW(2000):= UTL_RAW.SUBSTR(p_encrypted, 17);
        l_plain_raw RAW(2000);
    BEGIN
        l_plain_raw := DBMS_CRYPTO.DECRYPT(
            src => l_ciphertext,
            typ => DBMS_CRYPTO.ENCRYPT_AES256 +
                   DBMS_CRYPTO.CHAIN_CBC      +
                   DBMS_CRYPTO.PAD_PKCS5,
            key => p_key_raw,
            iv  => l_iv
        );
        RETURN UTL_RAW.CAST_TO_VARCHAR2(l_plain_raw);
    END decrypt_token;

    -- =========================================================================
    -- Private: encrypt_token
    -- Encrypts plain-text token using DBMS_CRYPTO AES256-CBC with random IV.
    -- Result: 16-byte-IV || ciphertext stored as RAW.
    -- =========================================================================
    FUNCTION encrypt_token (
        p_plain   IN VARCHAR2,
        p_key_raw IN RAW
    ) RETURN RAW IS
        l_iv         RAW(16)  := DBMS_CRYPTO.RANDOMBYTES(16);
        l_plain_raw  RAW(2000):= UTL_RAW.CAST_TO_RAW(p_plain);
        l_encrypted  RAW(2000);
    BEGIN
        l_encrypted := DBMS_CRYPTO.ENCRYPT(
            src => l_plain_raw,
            typ => DBMS_CRYPTO.ENCRYPT_AES256 +
                   DBMS_CRYPTO.CHAIN_CBC      +
                   DBMS_CRYPTO.PAD_PKCS5,
            key => p_key_raw,
            iv  => l_iv
        );
        -- Prepend IV so decrypt can recover it
        RETURN UTL_RAW.CONCAT(l_iv, l_encrypted);
    END encrypt_token;

    -- =========================================================================
    -- Private: get_plain_token
    -- Retrieves and decrypts the PAT for a given repository.
    -- =========================================================================
    FUNCTION get_plain_token (
        p_github_repo IN VARCHAR2,
        p_key_raw     IN RAW
    ) RETURN VARCHAR2 IS
        l_encrypted RAW(2000);
    BEGIN
        SELECT token_encrypted
          INTO l_encrypted
          FROM apex_backup_credentials
         WHERE github_repo = p_github_repo;

        RETURN decrypt_token(l_encrypted, p_key_raw);
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(
                -20200,
                'No credentials found for repository: ' || p_github_repo
            );
    END get_plain_token;

    -- =========================================================================
    -- Public: store_credential
    -- =========================================================================
    PROCEDURE store_credential (
        p_github_repo IN VARCHAR2,
        p_plain_token IN VARCHAR2,
        p_key_raw     IN RAW
    ) IS
        l_encrypted RAW(2000);
    BEGIN
        IF p_github_repo IS NULL OR p_plain_token IS NULL OR p_key_raw IS NULL THEN
            RAISE_APPLICATION_ERROR(-20201, 'All credential parameters are required.');
        END IF;

        l_encrypted := encrypt_token(p_plain_token, p_key_raw);

        MERGE INTO apex_backup_credentials tgt
        USING (SELECT p_github_repo AS github_repo FROM DUAL) src
           ON (tgt.github_repo = src.github_repo)
        WHEN MATCHED THEN
            UPDATE SET
                token_encrypted = l_encrypted,
                updated_at      = SYSTIMESTAMP
        WHEN NOT MATCHED THEN
            INSERT (github_repo, token_encrypted)
            VALUES (p_github_repo, l_encrypted);

        COMMIT;
    END store_credential;

    -- =========================================================================
    -- Public: run_all_backups
    -- =========================================================================
    PROCEDURE run_all_backups (p_key_raw IN RAW) IS
        l_token        VARCHAR2(500);
        l_success_cnt  NUMBER := 0;
        l_failure_cnt  NUMBER := 0;

        CURSOR c_configs IS
            SELECT config_id,
                   app_id,
                   app_label,
                   github_repo,
                   github_branch,
                   base_path
              FROM apex_backup_config
             WHERE is_enabled = 'Y'
             ORDER BY config_id;
    BEGIN
        FOR r IN c_configs LOOP
            BEGIN
                l_token := get_plain_token(r.github_repo, p_key_raw);

                apex_github_backup.backup_application(
                    p_app_id       => r.app_id,
                    p_github_token => l_token,
                    p_repo         => r.github_repo,
                    p_branch       => r.github_branch,
                    p_base_path    => r.base_path
                );

                l_success_cnt := l_success_cnt + 1;
            EXCEPTION
                WHEN OTHERS THEN
                    -- Failure already logged inside backup_application.
                    -- Continue to next application.
                    l_failure_cnt := l_failure_cnt + 1;
            END;
        END LOOP;

        -- Write a summary run entry
        apex_backup_logger.log_success(
            p_app_id    => 0,
            p_app_alias => 'RUNNER',
            p_repo      => 'ALL',
            p_branch    => 'N/A',
            p_file_path => 'BATCH_RUN',
            p_message   => 'Batch complete. Success: ' || l_success_cnt
                           || ', Failure: ' || l_failure_cnt
        );

    EXCEPTION
        WHEN OTHERS THEN
            apex_backup_logger.log_failure(
                p_app_id        => 0,
                p_app_alias     => 'RUNNER',
                p_repo          => 'ALL',
                p_branch        => 'N/A',
                p_file_path     => 'BATCH_RUN',
                p_error_message => 'Fatal runner error: ' || SQLERRM,
                p_error_code    => TO_CHAR(SQLCODE)
            );
            RAISE;
    END run_all_backups;

    -- =========================================================================
    -- Public: run_single_backup
    -- =========================================================================
    PROCEDURE run_single_backup (
        p_config_id IN NUMBER,
        p_key_raw   IN RAW
    ) IS
        l_token VARCHAR2(500);
        r       apex_backup_config%ROWTYPE;
    BEGIN
        SELECT * INTO r
          FROM apex_backup_config
         WHERE config_id = p_config_id;

        l_token := get_plain_token(r.github_repo, p_key_raw);

        apex_github_backup.backup_application(
            p_app_id       => r.app_id,
            p_github_token => l_token,
            p_repo         => r.github_repo,
            p_branch       => r.github_branch,
            p_base_path    => r.base_path
        );
    EXCEPTION
        WHEN NO_DATA_FOUND THEN
            RAISE_APPLICATION_ERROR(
                -20202,
                'Config ID ' || p_config_id || ' not found in apex_backup_config.'
            );
    END run_single_backup;

END apex_backup_runner;
/
