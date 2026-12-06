# shellcheck shell=bash
# ============================================================
# RTL Workspace Environment Loader
# ============================================================
# Source this file after setting RTL_ROOT, then call
# rtl_load_env. It loads local/env.sh and stops with a list
# of every missing setting. The required settings are the
# "export KEY=@KEY@" entries of the env.sh template.
# Compatible with macOS Bash 3.2.

rtl_load_env() {
    local env_file="$RTL_ROOT/local/env.sh"
    local template="$RTL_ROOT/common/templates/env.sh.example"
    local pattern='^export ([A-Z_][A-Z0-9_]*)=@[A-Z_][A-Z0-9_]*@$'
    local line key missing=""

    if [[ ! -f "$env_file" ]]; then
        echo "[ERROR] local/env.sh not found."
        echo "Run 'make env-init' first."
        exit 1
    fi

    if [[ ! -f "$template" ]]; then
        echo "[ERROR] Template not found: $template"
        exit 1
    fi

    if ! bash -n "$env_file"; then
        echo "[ERROR] local/env.sh has a syntax error."
        echo "Run 'make env-init' to regenerate it."
        exit 1
    fi

    source "$env_file"

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ $pattern ]]; then
            key="${BASH_REMATCH[1]}"
            declare -p "$key" >/dev/null 2>&1 || missing="$missing $key"
        fi
    done < "$template"

    if [[ -n "$missing" ]]; then
        echo "[ERROR] Missing settings in local/env.sh:$missing"
        echo "Run 'make env-init' and save to add them."
        exit 1
    fi
}
