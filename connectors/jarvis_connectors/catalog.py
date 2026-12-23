"""Non-secret connection requirements for a native setup assistant."""

from .auth import SCOPE

SOURCES = {
    "notion": {
        "auth": "internal_integration",
        "fields": [{"name": "token", "control": "secure", "required": True}],
        "actions": ["select_workspace", "share_pages", "verify_page"],
        "permissions": ["read_content"],
        "release_auth": "notion_oauth_with_server_exchange_pending",
    },
    "gmail": {
        "auth": "desktop_oauth_pkce",
        "auth_options": ["app_password_imap", "desktop_oauth_pkce"],
        "app_password_fields": ["account", "secret"],
        "app_password_scope": "inbox",
        "desktop_default_limit": 3,
        "fields": [],
        "developer_config": ["desktop_oauth_client"],
        "actions": ["select_google_account", "grant_readonly", "verify_mailbox"],
        "permissions": [SCOPE],
    },
    "imap": {
        "auth": "imap_tls_login",
        "reference": "docs/onboarding/imap.md",
        "default_limit": 20,
        "desktop_default_limit": 3,
        "fields": [
            {"name": "host", "control": "hostname", "required": True},
            {
                "name": "port",
                "control": "integer",
                "default": 993,
                "min": 1,
                "max": 65535,
            },
            {"name": "user", "control": "text", "required": True},
            {"name": "folder", "control": "ascii", "default": "INBOX"},
            {"name": "password", "control": "secure", "required": True},
        ],
        "actions": [
            "enable_imap",
            "create_app_password",
            "confirm_host",
            "verify_folder",
        ],
        "permissions": [
            "client_uses_examine_and_peek",
            "server_credentials_may_allow_writes",
        ],
    },
    "eml": {
        "auth": "local_file",
        "fields": [{"name": "path", "control": "file_or_directory", "required": True}],
        "actions": ["choose_eml", "confirm_import"],
        "permissions": ["read_selected_files"],
    },
}

MESSAGES = {
    "auth": "local_macos_messages",
    "command": ["jarvis-connect", "messages"],
    "fields": [
        {"name": "scope", "control": "chat_multi_select_or_all", "required": True},
        {"name": "background", "control": "toggle", "default": False},
    ],
    "actions": [
        "probe_local_database",
        "choose_chats",
        "bind",
        "sync",
        "verify_cache",
        "optional_background_check",
    ],
    "permissions": ["macos_full_disk_access_for_reader_if_required"],
    "filters": ["recently_deleted", "retracted", "spam_flag", "credential_patterns"],
}

BROWSER = {
    "auth": "read_local_history",
    "browsers": ["safari", "chrome", "edge", "brave"],
    "command": ["jarvis-connect", "browser"],
    "fields": [
        {"name": "include", "control": "profile_multi_select", "required": True},
        {"name": "exclude", "control": "domain_list"},
        {"name": "background", "control": "toggle", "default": False},
    ],
    "actions": [
        "discover",
        "probe",
        "choose_profiles",
        "bind",
        "sync",
        "verify_cache",
        "optional_background_check",
    ],
    "permissions": ["macos_history_access_for_reader_if_required"],
    "filters": [
        "web_only",
        "remove_query_and_fragment",
        "skip_search_auth_and_local",
        "domain_exclusions",
    ],
}

GITHUB = {
    "command": ["jarvis-connect", "github"],
    "auth": "github_cli_keyring_or_host_user_token",
    "auth_options": ["personal_access_token", "existing_gh_login"],
    "fields": [
        {"name": "include", "control": "repository_multi_select", "required": True},
        {"name": "background", "control": "toggle", "default": False},
    ],
    "actions": [
        "probe",
        "verify_account",
        "discover",
        "confirm_private_repos",
        "bind",
        "sync",
        "check_status",
        "optional_background_check",
    ],
    "permissions": [
        "metadata_read",
        "contents_read_for_commit_history",
        "pull_requests_read",
        "issues_read",
        "discussions_read_when_enabled",
    ],
    "release_auth": "github_app_user_authorization_pending",
}

X = {
    "command": ["jarvis-connect", "x"],
    "auth": "local_archive",
    "fields": [
        {"name": "account", "control": "handle", "required": True},
        {"name": "path", "control": "zip", "required": True},
        {
            "name": "selected",
            "control": "multi_select",
            "required": True,
            "options": ["post", "reply", "bookmark", "like"],
        },
    ],
    "actions": ["choose_archive", "confirm_account", "select_categories", "import", "verify_receipt"],
    "permissions": ["read_selected_zip"],
    "scheduled": False,
}

WHATSAPP = {
    "auth": "local_whatsapp_mac",
    "command": ["jarvis-connect", "whatsapp"],
    "fields": [
        {"name": "scope", "control": "chat_multi_select_or_all", "required": True},
        {"name": "exclude", "control": "chat_multi_select"},
        {"name": "background", "control": "toggle", "default": False},
    ],
    "actions": [
        "probe",
        "discover",
        "bind",
        "sync",
        "status",
        "search",
        "build",
        "deploy",
        "check-background",
        "pause",
        "resume",
        "resume-manual",
        "disconnect",
        "purge",
    ],
    "permissions": ["read_local_whatsapp_chat_storage", "optional_launch_agent"],
    "filters": ["hidden", "archived", "removed", "non_text", "credential_patterns"],
}
