# Oracle APEX Backup to GitHub

## Overview
This project provides a professional PL/SQL procedure designed to automate the backup of Oracle APEX applications directly to a GitHub repository. By leveraging the GitHub REST API and internal APEX packages, it ensures that your application source code is versioned and secured in an external repository.

## Features
- Full Application Export: Automates the generation of the .sql export file for any APEX application.
- GitHub Integration: Directly uploads or updates the export file in a specified GitHub repository and branch.
- Automated Versioning: Supports custom file paths or generates default timestamped filenames for consistent backups.
- Secure Transmission: Uses standard Oracle Web Services for encrypted communication.
- Robust Logging: Integration with APEX Debug for detailed execution tracing.

## Requirements
- Oracle Database 19c or higher.
- Oracle APEX 19.1 or higher.
- Outbound network access to api.github.com (configured via Oracle ACL).
- Oracle Wallet configured with the GitHub SSL certificate (or local DigiCert CA).
- GitHub Personal Access Token (PAT) with 'repo' permissions.

## Project Structure
- /src/apex_backup_app_to_github.sql: The core PL/SQL procedure.
- /docs/SETUP.md: Step-by-step installation and configuration guide.
- /docs/EXAMPLES.md: Practical usage scripts and scheduling examples.

## Quick Installation
1. Configure your Oracle environment (ACLs and Wallet).
2. Compile the procedure provided in /src/apex_backup_app_to_github.sql into your target schema.
3. Obtain a GitHub Personal Access Token.

## Usage Example
```sql
BEGIN
    apex_backup_app_to_github(
        p_app_id       => 101,
        p_github_token => 'your_github_token_here',
        p_repo         => 'username/repository-name',
        p_branch       => 'main'
    );
END;
/
```

## Security Disclaimer
This procedure handles sensitive GitHub tokens. Ensure that tokens are never logged in plain text or stored in insecure tables. It is recommended to use Oracle Key Vault or a secure encrypted table to manage tokens. The author is not responsible for any security breaches resulting from improper token management.

## License
This project is licensed under the MIT License.
