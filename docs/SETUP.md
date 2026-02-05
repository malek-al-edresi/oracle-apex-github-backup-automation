# Setup Guide

This document provides a step-by-step guide to configuring your Oracle environment and installing the APEX Backup to GitHub tool.

## 1. Prerequisites

### 1.1 Network Access (ACLs)
Your Oracle database must be allowed to make outbound HTTPS requests to the GitHub API. You must configure the Access Control List (ACL) for your database user.

Run the following as a user with administrative privileges (e.g., SYS):

```sql
BEGIN
    DBMS_NETWORK_ACL_ADMIN.append_host_ace (
        host       => 'api.github.com',
        lower_port => 443,
        upper_port => 443,
        ace        => xs$ace_type(
            privilege_list => xs$name_list('connect', 'resolve'),
            principal_name => 'YOUR_SCHEMA_NAME',
            principal_type => xs_acl.ptype_db
        )
    );
END;
/
```

### 1.2 Oracle Wallet
Since GitHub uses HTTPS, the Oracle database requires a Wallet containing the root/intermediate certificates of GitHub's SSL certificate.

1. Download the SSL certificates for `api.github.com`.
2. Use the `orapki` utility or Oracle Wallet Manager to add these certificates to a wallet.
3. Note the wallet path and password.

## 2. GitHub Configuration

### 2.1 Generate Personal Access Token (PAT)
1. Log in to your GitHub account.
2. Navigate to Settings > Developer settings > Personal access tokens > Tokens (classic).
3. Generate a new token with at least the 'repo' scope.
4. Copy and store the token securely. Do not share it.

## 3. Installation

### 3.1 Procedure Compilation
Compile the procedure found in `src/apex_backup_app_to_github.sql` into your target APEX workspace schema.

```bash
sqlplus schema_name/password@database @src/apex_backup_app_to_github.sql
```

## 4. Post-Installation Verification

Test the configuration by running a manual backup of a sample application:

```sql
SET SERVEROUTPUT ON
BEGIN
    apex_backup_app_to_github(
        p_app_id       => 100,
        p_github_token => 'ghp_YOUR_TOKEN',
        p_repo         => 'owner/repo'
    );
END;
/
```

Confirm that the file appears in your GitHub repository under the `backups/` directory.
