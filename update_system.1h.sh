#!/bin/zsh

# <bitbar.title>macOS Software Update & Migration Toolkit</bitbar.title>
# <bitbar.version>v1.7.20</bitbar.version>
# <bitbar.author>pr-fuzzylogic</bitbar.author>
# <bitbar.author.github>pr-fuzzylogic</bitbar.author.github>
# <bitbar.desc>Monitors Homebrew and App Store updates, tracks history and stats.</bitbar.desc>
# <bitbar.dependencies>brew,mas</bitbar.dependencies>
# <bitbar.abouturl>https://github.com/pr-fuzzylogic/mac_software_updater</bitbar.abouturl>
# <swiftbar.hideSwiftBar>true</swiftbar.hideSwiftBar>
# <swiftbar.hideLastUpdated>true</swiftbar.hideLastUpdated>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>
# <swiftbar.hideAbout>true</swiftbar.hideAbout>

# ==============================================================================
# 1. GLOBAL CONFIGURATION
# ==============================================================================
SCRIPT_FILE="${0:a}"
autoload -Uz is-at-least
zmodload zsh/datetime

# Set standard locale to avoid parsing errors with grep or sort on different system languages
export LC_ALL=C
# Suppress mas CLI Spotlight auto-indexing warning
export MAS_NO_AUTO_INDEX=1
# Prevents package manager auto update during status checks avoiding timeout errors
export HOMEBREW_NO_AUTO_UPDATE=1
umask 077

MACOS_UPDATE_INTERVAL=21600
MACOS_LOCK_TIMEOUT=300
DEVTOOLS_LOCK_TIMEOUT=300
VULNS_LOCK_TIMEOUT=300
PLUGIN_CHECK_INTERVAL=3600
BREW_UPDATE_INTERVAL=600
MIN_FREE_DISK_SPACE_GB=10
VULNS_CHECK_INTERVAL=86400


# Extract version from the first 5 lines of a file, defaults to "Unknown"
extract_version() {
    if [[ ! -f "$1" ]]; then echo "Unknown"; return 1; fi
    local ver=$(head -n 5 "$1" | grep --color=never "<bitbar.version>" | sed 's/.*<bitbar.version>\(.*\)<\/bitbar.version>.*/\1/' | tr -d 'v \n\r')
    echo "${ver:-Unknown}"
}

# Paths
APP_DIR="$HOME/Library/Application Support/MacSoftwareUpdater"
HISTORY_FILE="$APP_DIR/update_history.log"
CONFIG_FILE="$APP_DIR/settings.conf"
ETAG_FILE="$APP_DIR/.plugin_etag"
PENDING_FLAG="$APP_DIR/.plugin_update_pending"
IGNORED_FILE="$APP_DIR/ignored_apps.conf"
MACOS_CACHE_FILE="$APP_DIR/.macos_updates_cache"
MACOS_LAST_CHECK_FILE="$APP_DIR/.last_macos_check"
MACOS_LOCK_FILE="$APP_DIR/.macos_check_lock"
VULNS_CACHE_FILE="$APP_DIR/.vulns_parsed_cache"
VULNS_LAST_CHECK_FILE="$APP_DIR/.last_vulns_parsed_check"
VULNS_LOCK_FILE="$APP_DIR/.vulns_check_lock"

# Ensure directories exist
mkdir -p "$APP_DIR"
chmod 700 "$APP_DIR" 2>/dev/null || true

typeset -a CONFIG_WARNINGS

add_config_warning() {
    local warning="$1"
    (( ${CONFIG_WARNINGS[(Ie)$warning]} == 0 )) && CONFIG_WARNINGS+=("$warning")
}

# Validate and load configuration safely
load_config_safely() {
    [[ ! -f "$CONFIG_FILE" ]] && return 0

    local raw_line trimmed_line key value line_no=0

    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
        ((line_no++))
        trimmed_line="${raw_line#"${raw_line%%[![:space:]]*}"}"
        trimmed_line="${trimmed_line%"${trimmed_line##*[![:space:]]}"}"

        [[ -z "$trimmed_line" || "$trimmed_line" == \#* ]] && continue

        if ! printf '%s\n' "$trimmed_line" | grep -qE '^[A-Z_]+="[^"]*"$'; then
            add_config_warning "Invalid config syntax on line $line_no."
            continue
        fi

        key="${trimmed_line%%=*}"
        value="${trimmed_line#*=}"
        value="${value#\"}"
        value="${value%\"}"

        case "$key" in
            "PREFERRED_TERMINAL")
                case "$value" in
                    "Terminal"|"iTerm2"|"Warp"|"Alacritty"|"Ghostty")
                        PREFERRED_TERMINAL="$value"
                        ;;
                    *)
                        add_config_warning "Invalid PREFERRED_TERMINAL value. Using default."
                        ;;
                esac
                ;;
            "MAS_ENABLED"|"MACOS_ENABLED"|"DEVTOOLS_ENABLED")
                case "$value" in
                    "0"|"1")
                        [[ "$key" == "MAS_ENABLED" ]] && MAS_ENABLED="$value"
                        [[ "$key" == "MACOS_ENABLED" ]] && MACOS_ENABLED="$value"
                        [[ "$key" == "DEVTOOLS_ENABLED" ]] && DEVTOOLS_ENABLED="$value"
                        ;;
                    *)
                        add_config_warning "Invalid $key value. Using default."
                        ;;
                esac
                ;;
            "DEVTOOLS_CHECK_INTERVAL")
                if printf '%s\n' "$value" | grep -qE '^[0-9]+$'; then
                    DEVTOOLS_CHECK_INTERVAL="$value"
                else
                    add_config_warning "Invalid DEVTOOLS_CHECK_INTERVAL value. Using default."
                fi
                ;;
            "UPDATE_BRANCH")
                if printf '%s\n' "$value" | grep -qE '^[A-Za-z0-9._/-]+$'; then
                    UPDATE_BRANCH="$value"
                else
                    add_config_warning "Invalid UPDATE_BRANCH value. Using default."
                fi
                ;;
            "AUTOSTART")
                AUTOSTART="$value"
                ;;
            "GLOBAL_REFRESH")
                case "$value" in
                    "0"|"1")
                        GLOBAL_REFRESH="$value"
                        ;;
                    *)
                        add_config_warning "Invalid GLOBAL_REFRESH value Using default"
                        ;;
                esac
                ;;
            *)
                add_config_warning "Unknown config key '$key' ignored."
                ;;
        esac
    done < "$CONFIG_FILE"
}

# Load configuration
PREFERRED_TERMINAL="Terminal"  # Default to Apple Terminal
MAS_ENABLED="1"
MACOS_ENABLED="1"
DEVTOOLS_ENABLED="0"
DEVTOOLS_CHECK_INTERVAL=86400
UPDATE_BRANCH="main"
GLOBAL_REFRESH="1"
load_config_safely

if [[ "$DEVTOOLS_ENABLED" == "1" ]] && command -v pipx >/dev/null 2>&1; then
    if ! is-at-least "1.16.0" "$(pipx --version 2>/dev/null)"; then
        add_config_warning "Tracking pipx requires version 1.16.0+ (JSON support)"
    fi
fi

# Extract version dynamically from the first 5 lines of the script. Needed for User-Agent and About
VERSION=$(extract_version "$SCRIPT_FILE")

# Failover & Network Config
URL_PRIMARY_BASE="https://raw.githubusercontent.com/pr-fuzzylogic/mac_software_updater/$UPDATE_BRANCH"
URL_BACKUP_BASE="https://codeberg.org/pr-fuzzylogic/mac_software_updater/raw/branch/$UPDATE_BRANCH"
USER_AGENT="MacSoftwareUpdater/$VERSION"
PROJECT_URL="https://github.com/pr-fuzzylogic/mac_software_updater"
PROJECT_URL_CB="https://codeberg.org/pr-fuzzylogic/mac_software_updater"

# Colors (Light/Dark mode support)
# Format: COLOR_LIGHT,COLOR_DARK
# SwiftBar automatically switches between these based on system theme WITHOUT needing a refresh.
# Text Color: Almost Black for Light Mode, Light Gray for Dark Mode
COLOR_INFO="#333333,#B0B0B0"
# Success (Green): Deep Emerald for Light, Neon Green for Dark
COLOR_SUCCESS="#007A33,#32D74B"
# Warning (Red): Deep Red for Light, Bright Red for Dark
COLOR_WARN="#D70015,#FF453A"
# Purple: Deep Indigo for Light, Pastel Purple for Dark
COLOR_PURPLE="#5856D6,#BF5AF2"
# Blue: Deep Blue for Light, Sky Blue for Dark
COLOR_BLUE="#0040DD,#54A0FF"
# Disabled (Gray): Medium Gray for Light, Dim Gray for Dark Mode
COLOR_DISABLED="#8E8E93,#636366"

# Set the path to Homebrew environment
if [[ -d "/opt/homebrew/bin" ]]; then
    export PATH="/opt/homebrew/bin:$PATH"
else
    export PATH="/usr/local/bin:$PATH"
fi

if [[ -d "$HOME/.cargo/bin" ]]; then
    export PATH="$HOME/.cargo/bin:$PATH"
fi
if [[ -d "$HOME/.local/bin" ]]; then
    export PATH="$HOME/.local/bin:$PATH"
fi

# ==============================================================================
# 2. PRE-FLIGHT CHECKS
# ==============================================================================

if ! command -v brew &> /dev/null; then
    if [[ "$1" == "run" ]]; then
        echo "❌ Error: Homebrew is not installed!"
        read -k1
        exit 1
    fi
    echo "⚠️ Brew Missing | color=red"
    echo "---"
    echo "Homebrew is strictly required | color=$COLOR_WARN"
    exit 0
fi

BREW_VER_RAW=$(brew --version 2>/dev/null | head -n1 | awk '{print $2}')
BREW_VER_CLEAN="${BREW_VER_RAW%%-*}"
if [[ -n "$BREW_VER_CLEAN" ]] && is-at-least "6.0.11" "$BREW_VER_CLEAN"; then
    VULNS_SUPPORTED=1
else
    VULNS_SUPPORTED=0
fi

# ==============================================================================
# 3. HELPER FUNCTIONS
# ==============================================================================

# Escape strings for SwiftBar param usage
# Escapes single quotes in a string to ensure safe usage within SwiftBar parameters.
# This function replaces every single quote with a sequence that remains valid when wrapped in shell commands.
# Necessary for handling file paths or arguments containing special characters to prevent syntax breakage in the menu.
swiftbar_sq_escape() {
  print -r -- "${1//\'/\'\\\'\'}"
}

typeset -A IGNORED_APPS_MAP

# Load to memory ignored apps
load_ignored_cache() {
    IGNORED_APPS_MAP=()
    if [[ -f "$IGNORED_FILE" ]]; then
        # Read type, id AND name
        while IFS='|' read -r type id name || [[ -n "$type" ]]; do
            local clean_type=$(echo "$type" | tr -cd '[:alnum:]')

            # Clean ID allowing alphanumeric, underscore, dot, slash, at and hyphen
            local clean_id=$(echo "$id" | tr -cd '[:alnum:]_./@-')

            # Skip invalid lines
            [[ -z "$clean_type" || -z "$clean_id" ]] && continue

            # Key is type pipe id
            local clean_key="${clean_type}|${clean_id}"

            # Value in the map is now the NAME stripped of newlines
            local clean_name=$(echo "${name:-$id}" | tr -d '\r\n')

            IGNORED_APPS_MAP[$clean_key]="$clean_name"
        done < "$IGNORED_FILE"
    fi
}

# Check if an app is ignored (cask or mas)
# Usage: is_ignored "type" "identifier"
is_ignored() {
    # Check if value exists for key using string test instead of arithmetic
    [[ -n "${IGNORED_APPS_MAP[$1|$2]}" ]]
}

load_ignored_cache

# Add app to ignore list (Supports: type|id|name)
add_ignored() {
    local type="$1" id="$2" name="${3:-$id}"
    # Remove pipes from name to prevent parsing errors
    name="${name//|/}"
    if ! is_ignored "$type" "$id"; then
        echo "${type}|${id}|${name}" >> "$IGNORED_FILE"
    fi
}

# Remove app from ignore list (Matches type|id ONLY)
remove_ignored() {
    local type="$1"
    local id="$2"
    # Delete line starting with type|id followed by pipe or EOL
    # This ensures strict matching of ID regardless of whether a name suffix exists
    [[ ! -f "$IGNORED_FILE" ]] && return 0
    local temp_file
    temp_file="$(mktemp "${TMPDIR:-/tmp}/ignored_removal.XXXXXX")"
    local removed=0
    local escaped_id="${id//\//\\/}"

    while IFS= read -r line || [[ -n "$line" ]]; do
        if echo "$line" | grep -qE "^${type}\|${escaped_id}(\||\$)"; then
            ((removed++)) || true
            continue
        fi
        echo "$line" >> "$temp_file"
    done < "$IGNORED_FILE"

    if [[ $removed -gt 0 ]]; then
        mv "$temp_file" "$IGNORED_FILE"
    else
        rm -f "$temp_file"
    fi
}

# Safely replaces configuration values using temporary files preventing regex injection
safe_config_update() {
    local key="$1"
    local value="$2"
    local config_file="$3"
    if [[ ! -f "$config_file" ]]; then return 1; fi
    local safe_value
    safe_value=$(echo "$value" | tr -cd '[:alnum:]_ .-')
    sed -i '' "s/^${key}=.*/${key}=\"${safe_value}\"/" "$config_file"
}

# Triggers SwiftBar menu refresh based on configuration avoiding strict URI matching issues
refresh_swiftbar() {
    if [[ "$GLOBAL_REFRESH" == "1" ]]; then
        open -g "swiftbar://refreshallplugins"
    else
        open -g "swiftbar://refreshplugin?name=$(basename "$SCRIPT_FILE")"
    fi
}

# Moves a freshly generated cache file into place and reports whether its content changed
# Returns 0 if the content differs from the previous cache or no cache existed yet, 1 if unchanged
# Background checks refresh SwiftBar only on change, so an unchanged result never starts another cycle
replace_cache_if_changed() {
    local new_file="$1"
    local target_file="$2"
    if [[ -f "$target_file" ]] && cmp -s "$new_file" "$target_file"; then
        rm -f "$new_file"
        return 1
    fi
    mv "$new_file" "$target_file"
    return 0
}

# Launch update script in the configured terminal app
launch_in_terminal() {
    local script_path="$1"
    shift
    local args=("${@:-all}")
    local terminal="${PREFERRED_TERMINAL:-Terminal}"

    local cmd="${(qq)script_path} run ${(@qq)args}"

    case "$terminal" in
        "iTerm2")
            # iTerm2 using AppleScript
            if [[ -d "/Applications/iTerm.app" ]]; then
                osascript <<EOF
tell application "iTerm"
    if not application "iTerm" is running then
        launch
    end if
    create window with default profile command "$cmd"
    activate
end tell
EOF
            else
                osascript <<EOF
tell application "Terminal"
    run
    do script "$cmd"
    activate
end tell
EOF
            fi
            ;;
        "Warp")
            # Warp terminal
            if [[ -d "/Applications/Warp.app" ]]; then
                # Force focus first
                osascript -e 'tell application "Warp" to activate'
                # Warp accepts args naturally, but constructing a clean command string is safer
                open -a Warp "$script_path" --args run "${args[@]}"
                osascript -e 'tell application "Warp" to activate'
            else
                osascript <<EOF
tell application "Terminal"
    run
    do script "$cmd"
    activate
end tell
EOF
            fi
            ;;
        "Alacritty")
            # Alacritty terminal
            if [[ -d "/Applications/Alacritty.app" ]]; then
                # Force focus first
                osascript -e 'tell application "Alacritty" to activate'
                open -a Alacritty --args -e zsh -c "$cmd; exec zsh"
                osascript -e 'tell application "Alacritty" to activate'
            else
                # Fallback to Terminal
                osascript <<EOF
tell application "Terminal"
    run
    do script "$cmd"
    activate
end tell
EOF
            fi
            ;;
        "Ghostty")
            # Ghostty terminal
            if [[ -d "/Applications/Ghostty.app" ]]; then
                open -na Ghostty --args -e zsh -c "$cmd; exec zsh"
            else
                # Fallback to Terminal
                osascript <<EOF
tell application "Terminal"
    run
    do script "$cmd"
    activate
end tell
EOF
            fi
            ;;
        *)
            osascript <<EOF
tell application "Terminal"
    run
    do script "$cmd"
    activate
end tell
EOF
            ;;
    esac
}

# Download with Failover (GitHub -> Codeberg)
# Usage: download_with_failover "filename.sh" "output_path"
download_with_failover() {
    local file_name="$1"
    local output_path="$2"

    # Try Primary (GitHub)
    # -f fails on HTTP errors (404), -L follows redirects, -s silent
    if curl -fLsS --proto '=https' --tlsv1.2 --connect-timeout 5 "$URL_PRIMARY_BASE/$file_name" -o "$output_path"; then
        echo "✅ GitHub available, file downloaded"
        return 0
    fi

    echo "⚠️ Primary source (Github) failed. Trying backup..."

    # Try Backup (Codeberg)
    if curl -fLsS --proto '=https' --tlsv1.2 --connect-timeout 8 "$URL_BACKUP_BASE/$file_name" -o "$output_path"; then
        echo "✅ Codeberg available, file downloaded"
        return 0
    fi
    echo "⚠️ Secondary source (Codeberg) failed too."
    return 1
}

# Calculate SHA256 Hash
calculate_hash() {
    if [[ ! -f "$1" ]]; then return 1; fi
    shasum -a 256 "$1" | awk '{print $1}'
}

# Truncate version string to a given limit (default 10) for menu readability
truncate_ver() {
    local ver="$1"
    local limit="${2:-10}"
    if [[ ${#ver} -gt $limit ]]; then
        # Subtract 2 for the dots
        echo "${ver:0:$((limit-2))}.."
    else
        echo "$ver"
    fi
}

# Clean version string by removing commit hashes (40-char hex after comma)
clean_version() {
    local ver="$1"
    if [[ "$ver" == *,* ]]; then
        local suffix="${ver#*,}"
        if [[ ${#suffix} -eq 40 && "$suffix" =~ ^[0-9a-fA-F]+$ ]]; then
            echo "${ver%%,*}"
            return
        fi
    fi
    echo "$ver"
}

# Manual application version check via iTunes Lookup API
# Redundant check: tries mdls first, falls back to defaults read (Info.plist)
check_manual_app_version() {
    local app_name="$1"
    local app_id="$2"
    local local_path="/Applications/$app_name.app"

    # Skip if application does not exist locally
    if [[ ! -d "$local_path" ]]; then return; fi

    # Try mdls (Spotlight metadata) as primary source
    local local_ver=$(mdls -name kMDItemVersion -raw "$local_path" 2>/dev/null)

    # Fallback to defaults read (Info.plist) if mdls is empty, null or fails
    if [[ -z "$local_ver" || "$local_ver" == "(null)" ]]; then
        local_ver=$(defaults read "$local_path/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null)
    fi

# Final validation of local version string
    if [[ -z "$local_ver" || "$local_ver" == "(null)" ]]; then return; fi

    # Auto-detect system region (e.g., 'en_US' -> 'us', 'pl_PL' -> 'pl')
    # fallback to 'us' if detection fails
    local raw_locale="$(defaults read NSGlobalDomain AppleLocale 2>/dev/null || echo '')"
    local store_region=""
    if [[ "$raw_locale" == *"@rg="* ]]; then
        store_region=$(echo "${raw_locale#*@rg=}" | cut -c1-2 | tr '[:upper:]' '[:lower:]')
    else
        store_region=$(echo "${raw_locale%%@*}" | cut -d'_' -f2 | tr '[:upper:]' '[:lower:]')
    fi

    if [[ -z "$store_region" || "$store_region" != [a-z][a-z] ]]; then
        store_region="us"
    fi

    # Request the Mac version; universal apps can have newer iPhone/iPad releases.
    # The Lookup API uses desktopSoftware for Mac apps.
    # plutil extracts 'results.0.version' safely
    local remote_ver=$(curl -sL --max-time 3 "https://itunes.apple.com/lookup?id=$app_id&country=$store_region&entity=desktopSoftware" \
        | plutil -extract results.0.version raw -o - - 2>/dev/null)

    # Validate if version was retrieved
    if [[ -z "$remote_ver" ]]; then return; fi

    # Compare versions using zsh is-at-least function
    if [[ "$local_ver" != "$remote_ver" ]]; then
        if ! is-at-least "$remote_ver" "$local_ver"; then
            echo "$app_name|$local_ver|$remote_ver|$app_id"
        fi
    fi
}



# Helper: Clean App Store Name (Removes leading ID/whitespace and trailing version info)
clean_mas_name() {
    # 1. Remove leading ID (digits + space), handling potential leading whitespace (^[[:space:]]*)
    # 2. Remove trailing version info (last parenthesis group)
    # 3. Trim whitespace via xargs
    echo "$1" | sed -E 's/^[[:space:]]*[0-9]+[[:space:]]+//' | sed -E 's/[[:space:]]*\([^)]+\)$//' | xargs
}

# ==============================================================================
# 4. MENU SUB FUNCTIONS
# ==============================================================================

check_for_updates_manual() {
    echo "Checking for updates..."

    local temp_headers="$(mktemp "${TMPDIR:-/tmp}/update_headers.XXXXXX")"
    local temp_body="$(mktemp "${TMPDIR:-/tmp}/update_body.XXXXXX")"

    trap 'rm -f "$temp_headers" "$temp_body"' EXIT

    local local_etag=""

    [[ -f "$ETAG_FILE" ]] && local_etag=$(cat "$ETAG_FILE")

    # Check ETag (Primary Source)
    local http_code=$(curl -s -o /dev/null -w "%{http_code}" -D "$temp_headers" \
        -H "If-None-Match: $local_etag" \
        -H "User-Agent: $USER_AGENT" \
        --connect-timeout 5 \
        "$URL_PRIMARY_BASE/update_system.1h.sh")

    if [[ "$http_code" == "304" ]]; then
        echo "✅ Status 304: No changes."
        rm -f "$PENDING_FLAG" "$temp_headers" "$temp_body"
        osascript -e "display notification \"Plugin is up to date.\" with title \"Mac Software Updater\""
        return 0
    fi

    # Download (Failover Logic)
    local source_verified="false"

    if [[ "$http_code" == "200" ]]; then
        if curl -s -o "$temp_body" "$URL_PRIMARY_BASE/update_system.1h.sh"; then
            grep -i "etag:" "$temp_headers" | awk '{print $2}' | tr -d '"\r\n' > "$ETAG_FILE"
            source_verified="true"
        fi
    fi

    if [[ "$source_verified" == "false" ]]; then
        echo "⚠️ Primary failed (HTTP $http_code). Downloading from Backup..."
        if curl -fLsS --connect-timeout 8 "$URL_BACKUP_BASE/update_system.1h.sh" -o "$temp_body"; then
            source_verified="true"
        fi
    fi

    if [[ "$source_verified" != "true" ]]; then
        echo "❌ Error: Update connection to GitHub and Codeberg failed."
        osascript -e "display alert \"Mac Software Updater\" message \"Update connection to Github and Codeberg failed.\" as critical"
        return 1
    fi

    # Verify & Compare
    local local_ver="${VERSION//v/}"
    local remote_ver=$(extract_version "$temp_body")
    local local_hash=$(calculate_hash "$SCRIPT_FILE")
    local remote_hash=$(calculate_hash "$temp_body")

    echo "Verify: Local v$local_ver vs Remote v$remote_ver"

    if [[ -z "$local_ver" || "$local_ver" == "Unknown" || -z "$remote_ver" || "$remote_ver" == "Unknown" ]]; then
        echo "❌ Critical Error: Could not determine version."
        return 1
    fi

    if [[ "$local_hash" == "$remote_hash" ]]; then
        echo "ℹ️ Files are identical."
        rm -f "$PENDING_FLAG"
        osascript -e "display notification \"You have the latest version (v$local_ver).\" with title \"Mac Software Updater\""

    elif [[ "$local_ver" == "$remote_ver" ]]; then
        echo "ℹ️ Version matches, but hashes not. Ignoring. Verify local and remote version, probably cosmetical changes..."
        rm -f "$PENDING_FLAG"
        osascript -e "display notification \"Up to date (v$local_ver).\" with title \"Mac Software Updater\""

    elif is-at-least "$remote_ver" "$local_ver"; then
        echo "⚠️ Remote version (v$remote_ver) is OLDER than local (v$local_ver)."
        rm -f "$PENDING_FLAG"
        osascript -e "display notification \"Server has older version (v$remote_ver).\" with title \"Mac Software Updater\" subtitle \"Keeping local v$local_ver.\""

    else
        echo "✅ Valid Update: v$remote_ver > v$local_ver"
        touch "$PENDING_FLAG"
        osascript -e "display notification \"New version v$remote_ver available!\" with title \"Mac Software Updater\" subtitle \"Click 'Update Everything' to install.\""
    fi
}

# ==============================================================================
# 5. ACTION HANDLING (ARGUMENTS)
# ==============================================================================

if [[ "$1" == "open_macos_settings" ]]; then
    open "x-apple.systempreferences:com.apple.Software-Update-Settings.extension" 2>/dev/null || open "/System/Library/PreferencePanes/SoftwareUpdate.prefPane" 2>/dev/null
    exit 0
fi

if [[ "$1" == "reveal_app" ]]; then
    app_path="$2"
    if [[ -e "$app_path" ]]; then
        open -R "$app_path"
    fi
    exit 0
fi

if [[ "$1" == "skip_unmonitored" ]]; then
    app_path="$2"
    app_name="$3"
    if [[ -n "$app_path" ]]; then
        if ! grep -qxF "$app_path" "$APP_DIR/skip_unmonitored.conf" 2>/dev/null; then
            echo "$app_path" >> "$APP_DIR/skip_unmonitored.conf"
        fi
        osascript -e "display notification \"$app_name added to skip list\" with title \"Mac Software Updater\""
        # remove explicit refresh call to prevent race conditions with swiftbar native refresh parameter
    fi
    exit 0
fi

if [[ "$1" == "unskip_unmonitored" ]]; then
    app_path="$2"
    app_name="$3"
    if [[ -n "$app_path" && -f "$APP_DIR/skip_unmonitored.conf" ]]; then
        # generate temporary file for safe removal of path from configuration
        temp_file="$(mktemp "${TMPDIR:-/tmp}/unskip.XXXXXX")"
        grep -vxF "$app_path" "$APP_DIR/skip_unmonitored.conf" > "$temp_file" || true
        mv "$temp_file" "$APP_DIR/skip_unmonitored.conf"
        osascript -e "display notification \"$app_name removed from skip list\" with title \"Mac Software Updater\""
    fi
    exit 0
fi

if [[ "$1" == "launch_setup" ]]; then
    load_config_safely
    launch_in_terminal "$APP_DIR/setup_mac.sh" "migrate"
    exit 0
fi

if [[ "$1" == "refresh_now" ]]; then
    () {
        local LAST_PLUGIN_CHECK_FILE="$APP_DIR/.last_plugin_check"
        local CURRENT_TIME=$(date +%s)
        local LAST_TIME=$(cat "$LAST_PLUGIN_CHECK_FILE" 2>/dev/null)
        [[ -z "$LAST_TIME" || ! "$LAST_TIME" =~ ^[0-9]+$ ]] && LAST_TIME=0

        if (( CURRENT_TIME - LAST_TIME >= PLUGIN_CHECK_INTERVAL )); then
            check_for_updates_manual >/dev/null
            echo "$CURRENT_TIME" > "$LAST_PLUGIN_CHECK_FILE"
        fi
    }

    rm -f "$MACOS_CACHE_FILE" "$MACOS_LAST_CHECK_FILE" "$MACOS_LOCK_FILE"

    refresh_swiftbar
    exit 0
fi

# Change Interval
if [[ "$1" == "change_interval" ]]; then
    SELECTION=$(osascript -e 'choose from list {"1 hour", "2 hours", "6 hours", "12 hours", "1 day"} with title "Update Frequency" with prompt "Select how often to check for updates:" default items "1 hour"')

    if [[ "$SELECTION" == "false" ]]; then
        exit 0
    fi

    NEW_SUFFIX=""
    case "$SELECTION" in
        "1 hour")   NEW_SUFFIX="1h" ;;
        "2 hours")  NEW_SUFFIX="2h" ;;
        "6 hours")  NEW_SUFFIX="6h" ;;
        "12 hours") NEW_SUFFIX="12h" ;;
        "1 day")    NEW_SUFFIX="1d" ;;
        *)          exit 1 ;;
    esac

    DIR=$(dirname "$SCRIPT_FILE")
    # Clean current name and apply new suffix
    NEW_PATH="$DIR/update_system.${NEW_SUFFIX}.sh"

    if [[ "$SCRIPT_FILE" != "$NEW_PATH" ]]; then
        mv "$SCRIPT_FILE" "$NEW_PATH" && chmod +x "$NEW_PATH"
        osascript -e "display notification \"Update frequency changed to $SELECTION.\" with title \"Mac Software Updater\""
        sleep 2
        open -g "swiftbar://refreshallplugins"
    else
         osascript -e "display notification \"Frequency is already set to $SELECTION.\" with title \"Mac Software Updater\""
    fi
    exit 0
fi

# Toggle Autostart (SwiftBar)
if [[ "$1" == "toggle_autostart" ]]; then
    # Verify actual system state via AppleScript
    if osascript -e 'tell application "System Events" to get the name of every login item' 2>/dev/null | grep -q "SwiftBar"; then
        osascript -e 'tell application "System Events" to delete login item "SwiftBar"'
        NEW_STATE="0"
        MSG="SwiftBar removed from Login Items."
    else
        osascript -e 'tell application "System Events" to make login item at end with properties {path:"/Applications/SwiftBar.app", hidden:false}' >/dev/null 2>&1
        NEW_STATE="1"
        MSG="SwiftBar added to Login Items."
    fi

    # Update configuration file to reflect new state
    if [[ ! -f "$CONFIG_FILE" ]]; then
        mkdir -p "$APP_DIR"
        echo "AUTOSTART=\"$NEW_STATE\"" > "$CONFIG_FILE"
    else
        if grep -q "^AUTOSTART=" "$CONFIG_FILE" 2>/dev/null; then
            safe_config_update "AUTOSTART" "$NEW_STATE" "$CONFIG_FILE"
        else
            echo "AUTOSTART=\"$NEW_STATE\"" >> "$CONFIG_FILE"
        fi
    fi

    osascript -e "display notification \"$MSG\" with title \"Mac Software Updater\""
    exit 0
fi

# Change Terminal App
if [[ "$1" == "change_terminal" ]]; then
    # Detect available terminals
    typeset -a available_terminals
    available_terminals=("Terminal")

    [[ -d "/Applications/iTerm.app" ]] && available_terminals+=("iTerm2")
    [[ -d "/Applications/Warp.app" ]] && available_terminals+=("Warp")
    [[ -d "/Applications/Alacritty.app" ]] && available_terminals+=("Alacritty")
    [[ -d "/Applications/Ghostty.app" ]] && available_terminals+=("Ghostty")

    # Build AppleScript list
    terminal_list=$(printf '"%s", ' "${available_terminals[@]}" | sed 's/, $//')

    # Show selection dialog with current selection as default
    CURRENT="${PREFERRED_TERMINAL:-Terminal}"
    SELECTION=$(osascript -e "choose from list {$terminal_list} with title \"Terminal App Selection\" with prompt \"Select your preferred terminal for running updates:\" default items \"$CURRENT\"")

    if [[ "$SELECTION" == "false" ]]; then
        exit 0
    fi

    # Update config file
    if [[ ! -f "$CONFIG_FILE" ]]; then
        mkdir -p "$APP_DIR"
        cat > "$CONFIG_FILE" << EOF
# Mac Software Updater Configuration
# Generated on $(date)

# Terminal app to use for running updates
# Valid values: Terminal, iTerm2, Warp, Alacritty, Ghostty
PREFERRED_TERMINAL="$SELECTION"
EOF
        chmod 600 "$CONFIG_FILE" 2>/dev/null || true
    else
        # Update existing config
        if grep -q "^PREFERRED_TERMINAL=" "$CONFIG_FILE" 2>/dev/null; then
            sed -i '' "s/^PREFERRED_TERMINAL=.*/PREFERRED_TERMINAL=\"$SELECTION\"/" "$CONFIG_FILE"
        else
            echo "PREFERRED_TERMINAL=\"$SELECTION\"" >> "$CONFIG_FILE"
        fi
    fi

    if [[ "$SELECTION" == "$CURRENT" ]]; then
        osascript -e "display notification \"Terminal is already set to $SELECTION.\" with title \"Mac Software Updater\""
    else
        osascript -e "display notification \"Terminal changed to $SELECTION.\" with title \"Mac Software Updater\""
    fi

    exit 0
fi

# Change Update Branch (Stable/Beta)
if [[ "$1" == "change_branch" ]]; then
    # Detect current state for default selection
    CURRENT="${UPDATE_BRANCH:-main}"
    DEFAULT_ITEM="Stable (Main)"
    if [[ "$CURRENT" == "develop" ]]; then
        DEFAULT_ITEM="Beta (Develop)"
    fi

    # Show selection dialog
    SELECTION=$(osascript -e "choose from list {\"Stable (Main)\", \"Beta (Develop)\"} with title \"Update Channel\" with prompt \"Select update source:\" default items \"$DEFAULT_ITEM\"")

    if [[ "$SELECTION" == "false" ]]; then
        exit 0
    fi

    # Map selection to branch name
    NEW_BRANCH="main"
    if [[ "$SELECTION" == "Beta (Develop)" ]]; then
        NEW_BRANCH="develop"
    fi

    # Check if change is actually needed
    if [[ "$NEW_BRANCH" == "$CURRENT" ]]; then
        osascript -e "display notification \"Already on $SELECTION channel.\" with title \"Mac Software Updater\""
        exit 0
    fi

    echo "⚙️ Switching to: $SELECTION..."

    # Update Configuration File
    if [[ ! -f "$CONFIG_FILE" ]]; then
        mkdir -p "$APP_DIR"
        echo "UPDATE_BRANCH=\"$NEW_BRANCH\"" > "$CONFIG_FILE"
    else
        if grep -q "^UPDATE_BRANCH=" "$CONFIG_FILE" 2>/dev/null; then
            sed -i '' "s/^UPDATE_BRANCH=.*/UPDATE_BRANCH=\"$NEW_BRANCH\"/" "$CONFIG_FILE"
        else
            echo "UPDATE_BRANCH=\"$NEW_BRANCH\"" >> "$CONFIG_FILE"
        fi
    fi

    # Update URLs in memory immediately
    URL_PRIMARY_BASE="https://raw.githubusercontent.com/pr-fuzzylogic/mac_software_updater/$NEW_BRANCH"
    URL_BACKUP_BASE="https://codeberg.org/pr-fuzzylogic/mac_software_updater/raw/branch/$NEW_BRANCH"

    # Force Download and Overwrite
    TEMP_TARGET="$(mktemp "${TMPDIR:-/tmp}/update_system.branch_switch.XXXXXX")"
    trap 'rm -f "$TEMP_TARGET"' EXIT

    echo "⬇️ Downloading version from $NEW_BRANCH..."

    if download_with_failover "update_system.1h.sh" "$TEMP_TARGET"; then
        if grep -q "bitbar.title" "$TEMP_TARGET"; then
            mv "$TEMP_TARGET" "$SCRIPT_FILE" && chmod +x "$SCRIPT_FILE"

            # Clean up flags
            rm -f "$PENDING_FLAG"
            rm -f "$ETAG_FILE"

            osascript -e "display notification \"Switched to $SELECTION channel.\" with title \"Mac Software Updater\""
            refresh_swiftbar
        else
            echo "❌ Error: Downloaded file corrupt."
            osascript -e "display alert \"Mac Software Updater\" message \"Error: Downloaded file corrupt.\" as critical"
        fi
    else
        echo "❌ Error: Could not download from $NEW_BRANCH."
        osascript -e "display alert \"Mac Software Updater\" message \"Connection failed. Reverting config.\" as critical"
        sed -i '' "s/^UPDATE_BRANCH=.*/UPDATE_BRANCH=\"$CURRENT\"/" "$CONFIG_FILE"
    fi
    exit 0
fi
# Update Single App (launches in user's configured terminal via launch_in_terminal)
if [[ "$1" == "update_app" ]]; then
    load_config_safely
    launch_in_terminal "$SCRIPT_FILE" "single" "$2" "$3" "$4" "$5" "$6"
    exit 0
fi

# Toggle DevTools Updates
if [[ "$1" == "toggle_devtools" ]]; then
    load_config_safely

    CURRENT_STATE="${DEVTOOLS_ENABLED:-0}"

    if [[ "$CURRENT_STATE" == "1" ]]; then
        NEW_STATE="0"
        MSG="Dev Tools updates DISABLED."
    else
        NEW_STATE="1"
        MSG="Dev Tools updates ENABLED."
    fi

    if [[ ! -f "$CONFIG_FILE" ]]; then
        mkdir -p "$APP_DIR"
        echo "DEVTOOLS_ENABLED=\"$NEW_STATE\"" > "$CONFIG_FILE"
    else
        if grep -q "^DEVTOOLS_ENABLED=" "$CONFIG_FILE" 2>/dev/null; then
            sed -i '' "s/^DEVTOOLS_ENABLED=.*/DEVTOOLS_ENABLED=\"$NEW_STATE\"/" "$CONFIG_FILE"
        else
            echo "DEVTOOLS_ENABLED=\"$NEW_STATE\"" >> "$CONFIG_FILE"
        fi
    fi

    osascript -e "display notification \"$MSG\" subtitle \"The plugin will now refresh to reflect this change.\" with title \"Dev Tools updates\""
    open -g "swiftbar://refreshallplugins"
    exit 0
fi

# Ignore App
if [[ "$1" == "ignore_app" ]]; then
    type="$2"  # brew, cask, mas, npm, pipx, cargo
    id="$3"    # package name or app ID
    name="${4:-$id}"  # display name (fallback to id)

    case "$type" in
        "brew")
            brew pin "$id" 2>/dev/null
            ;;
        "cask"|"mas"|"npm"|"pipx"|"cargo")
            add_ignored "$type" "$id" "$name"
            ;;
    esac
    osascript -e "display notification \"$name has been ignored.\" subtitle \"It will no longer appear in the updates list.\" with title \"App Ignored\""
    exit 0
fi

# Unignore App
if [[ "$1" == "unignore_app" ]]; then
    type="$2"
    id="$3"
    name="${4:-$id}"  # display name (fallback to id)

    case "$type" in
        "brew")
            brew unpin "$id" 2>/dev/null
            ;;
        "cask"|"mas"|"npm"|"pipx"|"cargo")
            remove_ignored "$type" "$id"
            ;;
    esac
    osascript -e "display notification \"$name has been restored.\" subtitle \"It will now appear in the updates list.\" with title \"App Restored\""
    exit 0
fi

# Toggle App Store Updates
if [[ "$1" == "toggle_mas" ]]; then
    # Force reload config
    load_config_safely

    CURRENT_STATE="${MAS_ENABLED:-1}"

    if [[ "$CURRENT_STATE" == "1" ]]; then
        NEW_STATE="0"
        MSG="App Store updates DISABLED."
    else
        NEW_STATE="1"
        MSG="App Store updates ENABLED."
    fi

    # Update Config File
    if [[ ! -f "$CONFIG_FILE" ]]; then
        mkdir -p "$APP_DIR"
        echo "MAS_ENABLED=\"$NEW_STATE\"" > "$CONFIG_FILE"
    else
        if grep -q "^MAS_ENABLED=" "$CONFIG_FILE" 2>/dev/null; then
            sed -i '' "s/^MAS_ENABLED=.*/MAS_ENABLED=\"$NEW_STATE\"/" "$CONFIG_FILE"
        else
            echo "MAS_ENABLED=\"$NEW_STATE\"" >> "$CONFIG_FILE"
        fi
    fi

    osascript -e "display notification \"$MSG\" subtitle \"The plugin will now refresh to reflect this change.\" with title \"App Store updates\""
    exit 0
fi

if [[ "$1" == "toggle_macos" ]]; then
    load_config_safely
    CURRENT_STATE="${MACOS_ENABLED:-1}"

    if [[ "$CURRENT_STATE" == "1" ]]; then
        NEW_STATE="0"
        MSG="macOS System Updates checking DISABLED"
    else
        NEW_STATE="1"
        MSG="macOS System Updates checking ENABLED"
    fi

    if [[ ! -f "$CONFIG_FILE" ]]; then
        mkdir -p "$APP_DIR"
        echo "MACOS_ENABLED=\"$NEW_STATE\"" > "$CONFIG_FILE"
    else
        if grep -q "^MACOS_ENABLED=" "$CONFIG_FILE" 2>/dev/null; then
            safe_config_update "MACOS_ENABLED" "$NEW_STATE" "$CONFIG_FILE"
        else
            echo "MACOS_ENABLED=\"$NEW_STATE\"" >> "$CONFIG_FILE"
        fi
    fi

    osascript -e "display notification \"$MSG\" with title \"Mac Software Updater\""
    open -g "swiftbar://refreshallplugins"
    exit 0
fi

# Toggle Refresh Mode
if [[ "$1" == "toggle_refresh" ]]; then
    load_config_safely
    CURRENT_STATE="${GLOBAL_REFRESH:-1}"

    if [[ "$CURRENT_STATE" == "1" ]]; then
        NEW_STATE="0"
        MSG="Global refresh DISABLED"
    else
        NEW_STATE="1"
        MSG="Global refresh ENABLED"
    fi

    if [[ ! -f "$CONFIG_FILE" ]]; then
        mkdir -p "$APP_DIR"
        echo "GLOBAL_REFRESH=\"$NEW_STATE\"" > "$CONFIG_FILE"
    else
        if grep -q "^GLOBAL_REFRESH=" "$CONFIG_FILE" 2>/dev/null; then
            safe_config_update "GLOBAL_REFRESH" "$NEW_STATE" "$CONFIG_FILE"
        else
            echo "GLOBAL_REFRESH=\"$NEW_STATE\"" >> "$CONFIG_FILE"
        fi
    fi

    osascript -e "display notification \"$MSG\" with title \"Mac Software Updater\""
    open -g "swiftbar://refreshallplugins"
    exit 0
fi

# About Dialog
if [[ "$1" == "about_dialog" ]]; then
    TERM_APP="/System/Applications/Utilities/Terminal.app"

    BUTTON=$(osascript -e 'on run {ver, termPath}' -e 'tell application "System Events"' -e 'activate' -e 'set myResult to display dialog "Mac Software Updater" & return & "Version " & ver & return & return & "An automated toolkit to monitor and update Homebrew & App Store applications." & return & return & "Created by: pr-fuzzylogic" with title "About" buttons {"Visit Codeberg", "Visit GitHub", "Close"} default button "Close" cancel button "Close" with icon POSIX file (termPath & "/Contents/Resources/Terminal.icns")' -e 'return button returned of myResult' -e 'end tell' -e 'end run' -- "$VERSION" "$TERM_APP")

    if [[ "$BUTTON" == "Visit GitHub" ]]; then
        open "$PROJECT_URL"
    elif [[ "$BUTTON" == "Visit Codeberg" ]]; then
        open "$PROJECT_URL_CB"
    fi
    exit 0
fi

# Launch Update in Terminal
if [[ "$1" == "launch_update" ]]; then
    # Force reload config to ensure latest terminal choice is used
    load_config_safely
    launch_in_terminal "$SCRIPT_FILE" "$2"
    exit 0
fi

# Manual Update Check
if [[ "$1" == "check_updates" ]]; then
    check_for_updates_manual
    exit 0
fi

# Main Update Execution (Run)
if [[ "$1" == "run" ]]; then
    MODE="${2:-all}"

    set -e
    set -o pipefail

    local free_space
    free_space=$(/bin/df -g / | awk 'NR==2 {print $4}')
    if (( free_space < MIN_FREE_DISK_SPACE_GB )); then
        echo "ERROR: Low disk space detected. Only ${free_space}GB available."
        echo "A minimum of ${MIN_FREE_DISK_SPACE_GB}GB is required to proceed with updates."
        echo "Aborting."
        exit 1
    fi

    # --- SINGLE APP UPDATE ---
    if [[ "$MODE" == "single" ]]; then
        type="$3"  # brew, cask, mas, npm, pipx, cargo
        id="$4"    # package name or app ID
        name="${5:-$id}"  # display name (fallback to id)
        old_ver="${6:-?}"
        new_ver="${7:-?}"

        echo "🚀 Updating $name ($old_ver -> $new_ver)..."
        echo "---------------------------"

        case "$type" in
            "brew"|"cask")
            brew upgrade "$id"
            ;;
        "mas")
            # Use upgrade instead of install to force update for existing apps
            if [[ "$MAS_ENABLED" == "1" ]]; then
                local installed_mas_ids=$(mas list 2>/dev/null | awk '{print $1}')
                if grep -q "^${id}$" <<< "$installed_mas_ids"; then
                    mas upgrade "$id" || true
                else
                    mas install "$id" || true
                fi
            else
                echo "❌ Error: App Store updates are disabled."
                exit 1
            fi
            ;;
        "npm")
            npm update -g "$id"
            ;;
        "pipx")
            pipx upgrade "$id"
            ;;
        "cargo")
            cargo install-update "$id"
            ;;
        esac

        # Log update to history
        timestamp=$(date +%s)
        # Format: timestamp|source|name|old_ver|new_ver|id
        if echo "$timestamp|$type|$name|$old_ver|$new_ver|$id" >> "$HISTORY_FILE"; then
            echo "📝 Added to history log."
        fi

        # Remove updated package from cache without dropping other updates
        if [[ "$type" == "npm" || "$type" == "pipx" || "$type" == "cargo" ]]; then
            rm -f "$APP_DIR/.devtools_cache"
            echo "0" > "$APP_DIR/.last_devtools_check" 2>/dev/null || true
        fi

        echo "---------------------------"
        echo "✅ Update Complete!"
        echo "🔄 Refreshing SwiftBar..."
        refresh_swiftbar
        echo "Done!"
        sleep 1
        exit 0
    fi

    # --- VULNERABILITY SCAN ---
    if [[ "$MODE" == "vulns_scan" ]]; then
        if [[ "$VULNS_SUPPORTED" != "1" ]]; then
            echo "Feature requires Homebrew 6.0.11 or newer"
            echo "Update Homebrew using brew update and try again"
            read -k1
            exit 1
        fi
        echo "Running complete vulnerability scan..."
        echo "---------------------------"
        brew vulns
        echo "---------------------------"
        echo "Scan complete. Press any key to exit."
        read -k1
        exit 0
    fi
    # --- PLUGIN UPDATE SECTION ---
    if [[ "$MODE" == "all" || "$MODE" == "plugin" ]]; then
        if [[ -f "$PENDING_FLAG" ]]; then
            echo "🚀 Updating toolkit components..."
            if download_with_failover "setup_mac.sh" "$APP_DIR/setup_mac.sh"; then
                chmod +x "$APP_DIR/setup_mac.sh"
            fi
            if download_with_failover "uninstall.sh" "$APP_DIR/uninstall.sh"; then
                chmod +x "$APP_DIR/uninstall.sh"
            fi

            TEMP_TARGET="$(mktemp "${TMPDIR:-/tmp}/update_system.selfupdate.XXXXXX")"

            trap 'rm -f "$TEMP_TARGET"' EXIT

            if download_with_failover "update_system.1h.sh" "$TEMP_TARGET"; then
                mv "$TEMP_TARGET" "$SCRIPT_FILE" && chmod +x "$SCRIPT_FILE"
                rm -f "$PENDING_FLAG"
                echo "✅ Toolkit updated successfully."

                # If only updating plugin, refresh and exit
                if [[ "$MODE" == "plugin" ]]; then
                    echo "🔄 Refreshing SwiftBar..."
                    refresh_swiftbar
                    echo "Done!"
                    sleep 1
                    exit 0
                else
                    echo "➡️ Proceeding with system apps..."
                fi
            elif [[ "$MODE" == "plugin" ]]; then
                exit 1
            fi
        elif [[ "$MODE" == "plugin" ]]; then
            echo "ℹ️ No pending plugin updates found."
            sleep 1
            exit 0
        fi
    fi

    # --- SYSTEM UPDATE SECTION ---
    if [[ "$MODE" == "all" || "$MODE" == "system" ]]; then

        echo "🚀 Starting System Update (Homebrew & MAS)..."
        echo "---------------------------"

        echo "📦 Updating Homebrew Database..."
        # implement retry loop for homebrew update to prevent lockfile contention
        local max_retries=6
        local retry_count=0
        local update_success=false

        while [[ $retry_count -lt $max_retries ]]; do
            if update_output=$(brew update 2>&1); then
                echo "$update_output"
                update_success=true
                break
            else
                echo "$update_output"
                if echo "$update_output" | grep -q "Failed to download"; then
                    echo "⚠️ Network error detected. Waiting 10 seconds before retrying..."
                    sleep 10
                else
                    echo "⚠️ Homebrew update failed. Waiting 5 seconds before retrying..."
                    sleep 5
                fi
                ((++retry_count))
            fi
        done

        if [[ "$update_success" == "false" ]]; then
            echo "❌ Error: Homebrew update failed after multiple retries."
            exit 1
        fi

        # Analyze pending updates to create a snapshot before upgrading
        echo "🔍 Analyzing pending updates..."
        typeset -a update_log_buffer
        integer count_brew_pending=0
        integer count_mas_pending=0
        timestamp=$(date +%s)

        # Parse 'brew outdated' output using ZSH line splitting flag (f)
        raw_brew_outdated=$(brew outdated --verbose --greedy || true)
        typeset -a brew_targets
        for line in "${(@f)raw_brew_outdated}"; do
            if [[ "$line" == *"("*")"* ]]; then
                name=${line%% *}
                # Escape parenthesis here too (Brew section)
                old_ver=${${line#*\(}%%\)*}
                new_ver=${line##* }

                src="brew"
                [[ "$line" == *"!="* ]] && src="cask"

                # Check if ignored (skip adding to updates)
                if [[ "$src" == "cask" ]] && is_ignored "cask" "$name"; then
                     echo "🚫 Skipping ignored cask: $name"
                     continue
                fi

                brew_targets+=("$name")
                update_log_buffer+=("$timestamp|$src|$name|$old_ver|$new_ver")
                ((++count_brew_pending))
            fi
        done

        # Parse 'mas outdated' output
        if [[ "$MAS_ENABLED" == "1" ]] && command -v mas &> /dev/null; then
            # Redirect stderr to /dev/null to suppress warnings completely
            raw_mas_outdated=$(mas outdated 2>/dev/null || true)
            for line in "${(@f)raw_mas_outdated}"; do
                # Ignore non-application lines. Valid lines MUST start with a number (App ID)
                [[ ! "$line" =~ ^[[:space:]]*[0-9]+ ]] && continue
                [[ -z "$line" ]] && continue

                # Extract ID (First word) - safe string manipulation
                app_id=${line%% *}

                # Skip ignored apps before adding to log buffer
                if is_ignored "mas" "$app_id"; then
                    continue
                fi

                # Extract Version Info (Content inside the LAST parentheses)
                # Uses printf for safety against special chars, greedily removes up to last open paren
                ver_info=$(printf '%s\n' "$line" | sed -E 's/.*\(//; s/\)$//')

                # Clean Name using shared function
                app_name=$(clean_mas_name "$line")

                # Split Versions (Old -> New)
                if [[ "$ver_info" == *"->"* ]]; then
                    old_ver=${ver_info%% ->*}
                    new_ver=${ver_info##*-> }
                else
                    old_ver="?"
                    new_ver="$ver_info"
                fi

                # Add to buffer
                update_log_buffer+=("$timestamp|mas|$app_name|$old_ver|$new_ver|$app_id")
                ((++count_mas_pending))
            done
        fi

        # Execute updates
        echo "🍺 Upgrading Homebrew Formulae and Casks ($count_brew_pending pending)..."

        # Capture brew upgrade output to detect renamed casks
        if [[ ${#brew_targets[@]} -gt 0 ]]; then
            temp_upgrade_log="$(mktemp "${TMPDIR:-/tmp}/brew_upgrade_log.XXXXXX")"
            brew upgrade --greedy "${brew_targets[@]}" 2>&1 | tee "$temp_upgrade_log" || true
            upgrade_output=$(cat "$temp_upgrade_log")
            rm -f "$temp_upgrade_log"
        else
            echo "✨ No Homebrew updates to install (ignored apps skipped)."
            upgrade_output=""
        fi

        # Check for renamed cask pattern and auto-migrate
        if echo "$upgrade_output" | grep -q "was renamed to"; then
            echo "🔄 Detected renamed cask(s), attempting auto-migration..."
            echo "$upgrade_output" | grep "was renamed to" | while read -r line; do
                old_cask=$(echo "$line" | sed -E "s/.*Cask ([^ ]+) was renamed to.*/\1/")
                new_cask=$(echo "$line" | sed -E "s/.*was renamed to ([^.]+).*/\1/")
                if [[ -n "$old_cask" && -n "$new_cask" ]]; then
                    echo "  Migrating: $old_cask → $new_cask"
                    brew uninstall --cask "$old_cask" 2>/dev/null || true
                    brew install --cask "$new_cask" 2>/dev/null || true
                fi
            done
            # Re-run upgrade to catch anything else
            echo "📦 Re-running upgrade after migration..."
            if [[ ${#brew_targets[@]} -gt 0 ]]; then
                 brew upgrade --greedy "${brew_targets[@]}" || true
            fi
        fi

        echo "🧹 Cleaning up..."
        brew cleanup --prune=all

        if [[ "$MAS_ENABLED" == "1" ]] && command -v mas &> /dev/null; then
            echo "🍎 Updating App Store Applications ($count_mas_pending pending)..."

            # Check if we have any ignored MAS apps
            has_ignored_mas=false
            if [[ -f "$IGNORED_FILE" ]] && grep -q "^mas|" "$IGNORED_FILE" 2>/dev/null; then
                has_ignored_mas=true
            fi

            if [[ "$has_ignored_mas" == "true" ]]; then
                # Update each non-ignored app individually to respect ignore list
                echo "   (Updating apps individually to respect ignore list)"
                mas outdated 2>/dev/null | while read -r line; do
                    [[ ! "$line" =~ ^[[:space:]]*[0-9]+ ]] && continue
                    app_id=${line%% *}
                    # Skip if this app is in our ignore list
                    if grep -qE "^mas\|${app_id}(\||$)" "$IGNORED_FILE" 2>/dev/null; then
                        continue
                    fi
                    mas upgrade "$app_id" || true
                done
            else
                # No ignored apps, use faster bulk upgrade
                mas upgrade || true
            fi
        fi

        if [[ "$DEVTOOLS_ENABLED" == "1" ]] && [[ -f "$APP_DIR/.devtools_cache" ]]; then
            echo "Upgrading Developer Tools"

            while IFS='|' read -r dev_mgr dev_pkg dev_old dev_new; do
                [[ -z "$dev_mgr" || -z "$dev_pkg" ]] && continue

                if is_ignored "$dev_mgr" "$dev_pkg"; then
                    continue
                fi

                echo "Upgrading $dev_pkg via $dev_mgr"
                case "$dev_mgr" in
                    "npm") npm update -g "$dev_pkg" || true ;;
                    "pipx") pipx upgrade "$dev_pkg" || true ;;
                    "cargo") cargo install-update "$dev_pkg" || true ;;
                esac

                update_log_buffer+=("$timestamp|$dev_mgr|$dev_pkg|$dev_old|$dev_new|$dev_pkg")
            done < "$APP_DIR/.devtools_cache"
            rm -f "$APP_DIR/.devtools_cache"
            echo "0" > "$APP_DIR/.last_devtools_check" 2>/dev/null || true
        fi

        # Write snapshot to history log if updates occurred
        if [[ ${#update_log_buffer[@]} -gt 0 ]]; then
            mkdir -p "$(dirname "$HISTORY_FILE")"

            # Use 'printf' instead of 'print' to avoid "bad output format" errors
            if printf "%s\n" "${update_log_buffer[@]}" >> "$HISTORY_FILE"; then
                echo "📝 Logged ${#update_log_buffer[@]} updates details."
            else
                echo "❌ Failed to write to history file."
            fi

            # Keep file size manageable
            if [[ $(wc -l < "$HISTORY_FILE") -gt 500 ]]; then
                 tail -n 300 "$HISTORY_FILE" > "$HISTORY_FILE.tmp" && mv "$HISTORY_FILE.tmp" "$HISTORY_FILE"
            fi
        fi

        if [[ "$MACOS_ENABLED" == "1" && -s "$MACOS_CACHE_FILE" ]]; then
        echo "Opening System Settings for macOS updates..."
        open "x-apple.systempreferences:com.apple.Software-Update-Settings.extension" 2>/dev/null || open "/System/Library/PreferencePanes/SoftwareUpdate.prefPane" 2>/dev/null
    fi
fi

# Force vulnerability cache refresh after any updates are processed
if [[ "$VULNS_SUPPORTED" == "1" ]]; then
    rm -f "$VULNS_LAST_CHECK_FILE" 2>/dev/null || true
fi

echo "---------------------------"
    echo "✅ Update Complete!"
    echo "🔄 Refreshing SwiftBar..."
    refresh_swiftbar
    echo "Done!"
    sleep 1
    exit 0
fi

# ==============================================================================
# 6. BACKGROUND CHECKS & STATS
# ==============================================================================

# Check pending flag
update_available=0
[[ -f "$PENDING_FLAG" ]] && update_available=1

# Force local index refresh with cooldown
# Prevents lock contention and infinite refresh loops
LAST_UPDATE_FILE="$APP_DIR/.last_brew_update"
CURRENT_TIME=$(date +%s)
LAST_TIME=$(cat "$LAST_UPDATE_FILE" 2>/dev/null)
[[ -z "$LAST_TIME" || ! "$LAST_TIME" =~ ^[0-9]+$ ]] && LAST_TIME=0

if (( CURRENT_TIME - LAST_TIME > BREW_UPDATE_INTERVAL )); then
    HOMEBREW_NO_AUTO_UPDATE=0 brew update -q 2>/dev/null || true
    echo "$CURRENT_TIME" > "$LAST_UPDATE_FILE"
fi

# Check Homebrew for updates (filter pinned formulae and ignored casks)
# Discards stderr from brew outdated preventing timeout warnings and unparsed outputs
list_brew=$(brew outdated --verbose --greedy 2>/dev/null | grep -v "latest) != latest" | grep -v "^font-")

# Filter out pinned formulae
pinned_formulae=$(brew list --pinned 2>/dev/null | tr '\n' '|')
if [[ -n "$pinned_formulae" ]]; then
    list_brew=$(echo "$list_brew" | grep -vE "^(${pinned_formulae%|}) ")
fi

# OPTIMIZED: Filter out ignored CASKS using memory cache (One-pass)
typeset -a ignored_patterns
for key in ${(k)IGNORED_APPS_MAP}; do
    if [[ "$key" == cask\|* ]]; then
        # Extract ID and append to patterns (match start of line + ID + space)
        ignored_patterns+=("^${key#cask|} ")
    fi
done

if [[ ${#ignored_patterns[@]} -gt 0 ]]; then
    # Join patterns with pipe | to create a single regex: ^id1 |^id2 |^id3
    # (j:|:) is a Zsh flag to join array elements with |
    list_brew=$(grep -vE "${(j:|:)ignored_patterns}" <<< "$list_brew" || true)
fi

count_brew=$(echo -n "$list_brew" | grep -c -- '[^[:space:]]' || true)

# Check App Store for updates (filter ignored MAS apps)
list_mas=""
count_mas=0
if [[ "$MAS_ENABLED" == "1" ]] && command -v mas &> /dev/null; then
    list_mas=$(mas outdated)

    # OPTIMIZED: Filter out ignored MAS apps using memory cache
    typeset -a ignored_mas_patterns
    for key in ${(k)IGNORED_APPS_MAP}; do
        if [[ "$key" == mas\|* ]]; then
            # Match ID at start of line + TRAILING SPACE to avoid partial ID matches
            # e.g. ensure ID "123" doesn't match "12345"
            ignored_mas_patterns+=("^[[:space:]]*${key#mas|}[[:space:]]")
        fi
    done

    if [[ ${#ignored_mas_patterns[@]} -gt 0 ]]; then
        # Use <<< for safety and || true to prevent exit code 1 if all updates are ignored
        list_mas=$(grep -vE "${(j:|:)ignored_mas_patterns}" <<< "$list_mas" || true)
    fi

    count_mas=$(echo "$list_mas" | grep -E '^[[:space:]]*[0-9]+' | wc -l | tr -d ' ')
fi

# background checks section
typeset -a devtools_updates
count_devtools=0
list_devtools=""

if [[ "$DEVTOOLS_ENABLED" == "1" ]]; then
    CURRENT_TIME_DEV=$(date +%s)
    LAST_TIME_DEV=$(cat "$APP_DIR/.last_devtools_check" 2>/dev/null)
    [[ -z "$LAST_TIME_DEV" || ! "$LAST_TIME_DEV" =~ ^[0-9]+$ ]] && LAST_TIME_DEV=0

    if (( CURRENT_TIME_DEV - LAST_TIME_DEV >= DEVTOOLS_CHECK_INTERVAL )) || [[ ! -f "$APP_DIR/.devtools_installed_cache" ]]; then
        if [[ -f "$APP_DIR/.devtools_check_lock" ]]; then
            # Use macOS stat explicitly; GNU stat interprets -f as filesystem info.
            lock_age_dev=$(( CURRENT_TIME_DEV - $(/usr/bin/stat -f %m "$APP_DIR/.devtools_check_lock" 2>/dev/null || echo 0) ))
            (( lock_age_dev > DEVTOOLS_LOCK_TIMEOUT )) && rm -f "$APP_DIR/.devtools_check_lock"
        fi

        if [[ ! -f "$APP_DIR/.devtools_check_lock" ]]; then
            touch "$APP_DIR/.devtools_check_lock"
            (
                trap 'rm -f "$APP_DIR/.devtools_check_lock"' EXIT
                temp_cache="$(mktemp "${TMPDIR:-/tmp}/devtools_update.XXXXXX")"

                if command -v npm >/dev/null 2>&1; then
                    npm outdated -g --json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    if isinstance(data, dict):
        for pkg, info in data.items():
            c = info.get("current", "?")
            l = info.get("latest", "?")
            print(f"npm|{pkg}|{c}|{l}")
except Exception:
    pass
' >> "$temp_cache" 2>/dev/null || true
                fi

                if command -v pipx >/dev/null 2>&1; then
                    pipx list --outdated --output=json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    for pkg in data.get("data", {}).get("packages", []):
        p = pkg.get("package", "?")
        v = pkg.get("version", "?")
        l = pkg.get("latest_version", "?")
        print(f"pipx|{p}|{v}|{l}")
except Exception:
    pass
' >> "$temp_cache" 2>/dev/null || true
                fi

                if command -v cargo-install-update >/dev/null 2>&1 || { command -v cargo >/dev/null 2>&1 && cargo install-update --version >/dev/null 2>&1; }; then
                # This requires cargo-update package format package current latest
                cargo install-update -a --list | awk '/^[a-zA-Z0-9_-]+ v[0-9.]+ -> v[0-9.]+$/ {print "cargo|" $1 "|" $2 "|" $4}' | tr -d 'v' >> "$temp_cache" 2>/dev/null || true
            fi

            devtools_changed=0
            replace_cache_if_changed "$temp_cache" "$APP_DIR/.devtools_cache" && devtools_changed=1

            temp_installed="$(mktemp "${TMPDIR:-/tmp}/devtools_installed.XXXXXX")"
            if command -v npm >/dev/null 2>&1; then
                npm ls -g --depth=0 --json 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    deps = data.get("dependencies", {})
    for p in deps:
        print("npm|" + p + "|" + deps[p].get("version", ""))
except Exception:
    pass
' >> "$temp_installed" 2>/dev/null || true
            fi
            if command -v pipx >/dev/null 2>&1; then
                pipx list --short 2>/dev/null | awk '{print "pipx|" $1 "|" $2}' >> "$temp_installed" 2>/dev/null || true
            fi
            if command -v cargo >/dev/null 2>&1; then
                cargo install --list 2>/dev/null | awk '/^[a-zA-Z0-9_-]+ v/ { print "cargo|" $1 "|" substr($2, 2, length($2)-2) }' >> "$temp_installed" 2>/dev/null || true
            fi
            replace_cache_if_changed "$temp_installed" "$APP_DIR/.devtools_installed_cache" && devtools_changed=1

            date +%s > "$APP_DIR/.last_devtools_check"
            # Refresh only when results changed, otherwise the refreshed run would start the next cycle
            if (( devtools_changed )); then refresh_swiftbar; fi
        ) &!
    fi
fi

if [[ -f "$APP_DIR/.devtools_cache" ]]; then
        raw_devtools=$(cat "$APP_DIR/.devtools_cache")

        # Filter ignored tools
        typeset -a ignored_dev_patterns
        for key in ${(k)IGNORED_APPS_MAP}; do
            if [[ "$key" == npm\|* || "$key" == pipx\|* || "$key" == cargo\|* ]]; then
                ignored_dev_patterns+=("^${key//|/\\|}\|")
            fi
        done

        if [[ ${#ignored_dev_patterns[@]} -gt 0 ]]; then
            list_devtools=$(grep -vE "${(j:|:)ignored_dev_patterns}" <<< "$raw_devtools" || true)
        else
            list_devtools="$raw_devtools"
        fi

        count_devtools=$(echo -n "$list_devtools" | grep -c -- '[^[:space:]]' || true)
    fi
fi
# end of background checks

# Vulnerability checks section
count_vulns=0
if [[ "$VULNS_SUPPORTED" == "1" ]]; then
    CURRENT_TIME_VULNS=$(date +%s)
    LAST_TIME_VULNS=$(cat "$VULNS_LAST_CHECK_FILE" 2>/dev/null)
    [[ -z "$LAST_TIME_VULNS" || ! "$LAST_TIME_VULNS" =~ ^[0-9]+$ ]] && LAST_TIME_VULNS=0

    if (( CURRENT_TIME_VULNS - LAST_TIME_VULNS >= VULNS_CHECK_INTERVAL )) || [[ ! -f "$VULNS_CACHE_FILE" ]]; then
        if [[ -f "$VULNS_LOCK_FILE" ]]; then
            lock_age_vulns=$(( CURRENT_TIME_VULNS - $(/usr/bin/stat -f %m "$VULNS_LOCK_FILE" 2>/dev/null || echo 0) ))
            (( lock_age_vulns > ${VULNS_LOCK_TIMEOUT:-300} )) && rm -f "$VULNS_LOCK_FILE"
        fi

        if [[ ! -f "$VULNS_LOCK_FILE" ]]; then
            touch "$VULNS_LOCK_FILE"
            (
                trap 'rm -f "$VULNS_LOCK_FILE"' EXIT
                temp_vulns="$(mktemp "${TMPDIR:-/tmp}/vulns_update.XXXXXX")"

                # Extract package names and vulnerabilities
                HOMEBREW_NO_COLOR=1 brew vulns --severity=high 2>&1 | perl -pe 's/\e\[[\d;]*[a-zA-Z]//g' | awk '{ sub(/^[[:space:]]+/, "") } /^[^[:space:]]+ \([0-9]/ || /^(CVE|OSV)-/' > "$temp_vulns" || true

                vulns_changed=0
                replace_cache_if_changed "$temp_vulns" "$VULNS_CACHE_FILE" && vulns_changed=1
                date +%s > "$VULNS_LAST_CHECK_FILE"
                # Refresh only when results changed, otherwise the refreshed run would start the next cycle
                if (( vulns_changed )); then refresh_swiftbar; fi
            ) &!
        fi
    fi

    if [[ -f "$VULNS_CACHE_FILE" && -s "$VULNS_CACHE_FILE" ]]; then
        count_vulns=$(grep -c -E '^(CVE|OSV)-' "$VULNS_CACHE_FILE" 2>/dev/null || true)
    fi
fi


# MANUAL CHECK FOR GHOST APPS
# List of applications often missed by mas CLI
manual_updates_list=""
count_manual=0

if [[ "$MAS_ENABLED" == "1" ]]; then
    typeset -A ghost_apps
    ghost_apps=(
        "Keynote"                         "361285480"
        "Pages"                           "361309726"
        "Numbers"                         "361304891"
        "Pixelmator Pro"                  "6746662575"
        "Final Cut Pro"                   "1631624924"
        "Logic Pro"                       "1615087040"
        "iMovie"                          "408981434"
        "GarageBand"                      "682658836"
        "Xcode"                           "497799835"
        "Motion"                          "434290957"
        "Compressor"                      "424390742"
        "MainStage"                       "634159523"
    )

    for app_name in ${(k)ghost_apps}; do
        app_id=$ghost_apps[$app_name]

        # Prevent duplicate checks if mas CLI already detected the update
        if echo "$list_mas" | grep -q "$app_id"; then
            continue
        fi

        # Respect ignore list for Ghost Apps too
        # If user ignored this ID, do not perform manual check
        if is_ignored "mas" "$app_id"; then
            continue
        fi

        target_app="$app_name"
        if [[ -d "/Applications/${app_name} Creator Studio.app" ]]; then
            target_app="${app_name} Creator Studio"
        elif [[ ! -d "/Applications/${app_name}.app" ]]; then
            continue
        fi

        result=$(check_manual_app_version "$target_app" "$app_id")
        if [[ -n "$result" ]]; then
            manual_updates_list+="$result"$'\n'
            ((++count_manual))
        fi
    done
fi

typeset -a macos_updates
count_macos=0

if [[ "$MACOS_ENABLED" == "1" ]]; then
    CURRENT_TIME_MACOS=$(date +%s)
    LAST_TIME_MACOS=$(cat "$MACOS_LAST_CHECK_FILE" 2>/dev/null)
    [[ -z "$LAST_TIME_MACOS" || ! "$LAST_TIME_MACOS" =~ ^[0-9]+$ ]] && LAST_TIME_MACOS=0

    # Dynamic interval: check every 1 hour (3600s) if updates are pending, otherwise use default
    local current_macos_interval=$MACOS_UPDATE_INTERVAL
    if [[ -s "$MACOS_CACHE_FILE" ]]; then
        current_macos_interval=3600
    fi

    if (( CURRENT_TIME_MACOS - LAST_TIME_MACOS >= current_macos_interval )); then
        if [[ -f "$MACOS_LOCK_FILE" ]]; then
            lock_age=$(( CURRENT_TIME_MACOS - $(/usr/bin/stat -f %m "$MACOS_LOCK_FILE" 2>/dev/null || echo 0) ))
            (( lock_age > MACOS_LOCK_TIMEOUT )) && rm -f "$MACOS_LOCK_FILE"
        fi

        if [[ ! -f "$MACOS_LOCK_FILE" ]]; then
            touch "$MACOS_LOCK_FILE"
            (
                trap 'rm -f "$MACOS_LOCK_FILE"' EXIT
                temp_cache="$(mktemp "${TMPDIR:-/tmp}/macos_update.XXXXXX")"
                temp_raw="$(mktemp "${TMPDIR:-/tmp}/macos_raw.XXXXXX")"

                softwareupdate -l > "$temp_raw" 2>&1 &
                su_pid=$!
                ( sleep 90; kill -9 "$su_pid" 2>/dev/null ) &
                killer_pid=$!

                wait "$su_pid" 2>/dev/null
                kill -9 "$killer_pid" 2>/dev/null || true

                raw_output=$(cat "$temp_raw" 2>/dev/null || true)
                rm -f "$temp_raw"

                parsed_output=$(echo "$raw_output" | awk -F': ' '/Title:/ {print $2}' | cut -d',' -f1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
                if [[ -z "$parsed_output" ]]; then
                    parsed_output=$(echo "$raw_output" | grep -E '^\* ' | sed -E 's/^\*[[:space:]]*//;s/^[[:space:]]*Label:[[:space:]]*//;s/[[:space:]]*$//' || true)
                fi
                if echo "$raw_output" | grep -qi "No new software available"; then
                    parsed_output=""
                fi
                echo "$parsed_output" | grep -v '^$' > "$temp_cache" || true
                macos_changed=0
                replace_cache_if_changed "$temp_cache" "$MACOS_CACHE_FILE" && macos_changed=1
                date +%s > "$MACOS_LAST_CHECK_FILE"
                # Refresh only when results changed, otherwise the refreshed run would start the next cycle
                if (( macos_changed )); then refresh_swiftbar; fi
            ) &!
        fi
    fi

    if [[ -f "$MACOS_CACHE_FILE" ]]; then
        while IFS= read -r macos_line || [[ -n "$macos_line" ]]; do
            [[ -z "$macos_line" ]] && continue
            macos_updates+=("$macos_line")
            ((++count_macos))
        done < "$MACOS_CACHE_FILE"
    fi
fi

total=$((count_brew + count_mas + count_manual + count_macos + count_devtools))

# Collect installed stats
# Casks
raw_casks=$(brew list --cask --versions)
count_casks=$(echo -n "$raw_casks" | grep -c -- '[^[:space:]]' || true)

# Formulae
raw_formulae=$(brew list --formula --versions)
count_formulae=$(echo -n "$raw_formulae" | grep -c -- '[^[:space:]]' || true)

# MAS (App Store)
installed_mas=""
count_mas_installed=0
if [[ "$MAS_ENABLED" == "1" ]] && command -v mas &> /dev/null; then
    installed_mas=$(mas list)
    if [[ -z "$installed_mas" ]]; then
        count_mas_installed=0
    else
        count_mas_installed=$(echo "$installed_mas" | wc -l | tr -d ' ')
    fi
fi

count_devtools_installed=0
installed_npm=""
installed_pipx=""
installed_cargo=""

if [[ "$DEVTOOLS_ENABLED" == "1" && -f "$APP_DIR/.devtools_installed_cache" ]]; then
    installed_npm=$(awk -F'|' '$1=="npm" {print $2 " " $3}' "$APP_DIR/.devtools_installed_cache")
    installed_pipx=$(awk -F'|' '$1=="pipx" {print $2 " " $3}' "$APP_DIR/.devtools_installed_cache")
    installed_cargo=$(awk -F'|' '$1=="cargo" {print $2 " " $3}' "$APP_DIR/.devtools_installed_cache")
    count_devtools_installed=$(awk 'NF' "$APP_DIR/.devtools_installed_cache" | wc -l | tr -d ' ')
fi

total_installed=$((count_casks + count_formulae + count_mas_installed + count_devtools_installed))

# History Stats
count_7d=0
count_30d=0
history_7d=""
history_30d=""
# Track last printed date for grouping headers
last_date_7d=""
last_date_30d=""
current_time=$(date +%s)

if [[ -f "$HISTORY_FILE" ]]; then
    # Read file in reverse order (newest first) using macOS tail.
    while IFS='|' read -r log_time log_src log_name log_old log_new log_id; do

        # Skip legacy entries, invalid timestamps
        if [[ -z "$log_time" || ! "$log_time" =~ ^[0-9]+$ ]]; then continue; fi
        if [[ -z "$log_name" || -z "$log_new" ]]; then continue; fi

        # Calculate age of the update
        diff=$((current_time - log_time))

        # Stop processing if older than 30 days (optimization)
        if [[ $diff -gt 2592000 ]]; then break; fi

        # Determine Icon
        icon="terminal"
        [[ "$log_src" == "cask" ]] && icon="square.stack.3d.up"
        [[ "$log_src" == "mas" ]] && icon="bag"
        [[ "$log_src" == "npm" ]] && icon="n.square"
        [[ "$log_src" == "pipx" ]] && icon="p.square"
        [[ "$log_src" == "cargo" ]] && icon="c.square"

        # Clean up log_name for display (fixes corrupted entries with IDs or versions)
        clean_name=$(clean_mas_name "$log_name")

        # Truncate versions
        short_old=$(truncate_ver "$log_old")
        short_new=$(truncate_ver "$log_new")
        strftime -s log_date_str "%d %b" "$log_time"
        local link_param=""
        case "$log_src" in
            "brew") link_param=" href='https://formulae.brew.sh/formula/${log_name}'" ;;
            "cask") link_param=" href='https://formulae.brew.sh/cask/${log_name}'" ;;
            "npm") link_param=" href='https://www.npmjs.com/package/${log_name}'" ;;
            "pipx") link_param=" href='https://pypi.org/project/${log_name}/'" ;;
            "cargo") link_param=" href='https://crates.io/crates/${log_name}'" ;;
            "mas")
                # Checks if ID exists for backward compatibility
                if [[ -n "$log_id" ]]; then
                    link_param=" href='https://apps.apple.com/app/id${log_id}'"
                else
                    link_param=" href='https://apps.apple.com/search?term=${clean_name// /%20}'"
                fi
                ;;
        esac

        # Format date header line
        header_line="---- ${log_date_str}: | size=11 sfimage=calendar"

        # Format item line with visual indentation (spaces) instead of date
        # Use clean_name instead of raw log_name
        item_line="----    ${clean_name} [${short_old} → ${short_new}] | size=11 sfimage=$icon font=Monaco${link_param}"

        # Populate 7 Days Bucket
        if [[ $diff -le 604800 ]]; then
            if [[ "$log_date_str" != "$last_date_7d" ]]; then
                history_7d+="${header_line}"$'\n'
                last_date_7d="$log_date_str"
            fi
            history_7d+="${item_line}"$'\n'
            ((++count_7d))
        fi

        # Populate 30 Days Bucket (includes 7 days items)
        if [[ $diff -le 2592000 ]]; then
            if [[ "$log_date_str" != "$last_date_30d" ]]; then
                history_30d+="${header_line}"$'\n'
                last_date_30d="$log_date_str"
            fi
            history_30d+="${item_line}"$'\n'
            ((++count_30d))
        fi

    done < <(/usr/bin/tail -r "$HISTORY_FILE")
fi

UNMONITORED_FILE="$APP_DIR/unmonitored_apps.conf"
SKIP_UNMONITORED_FILE="$APP_DIR/skip_unmonitored.conf"

typeset -A GLOBAL_APP_NAME_COUNTS
if [[ -f "$UNMONITORED_FILE" ]]; then
    while IFS= read -r all_path; do
        [[ -z "$all_path" || ! -d "$all_path" ]] && continue
        all_name=$(basename "$all_path")
        all_name="${all_name%.app}"
        ((GLOBAL_APP_NAME_COUNTS[$all_name]++))
    done < "$UNMONITORED_FILE"
fi

if [[ -f "$UNMONITORED_FILE" ]]; then
    if [[ -f "$SKIP_UNMONITORED_FILE" && -s "$SKIP_UNMONITORED_FILE" ]]; then
        # fallback to true instead of cat to return empty string when all entries match filter
        unmonitored_paths=$(grep -vxFf "$SKIP_UNMONITORED_FILE" "$UNMONITORED_FILE" 2>/dev/null || true)
    else
        unmonitored_paths=$(cat "$UNMONITORED_FILE")
    fi

    typeset -a unmonitored_list
    typeset -A seen_unmonitored_paths
    typeset -A unmonitored_name_counts
    count_unmonitored=0

    while IFS= read -r chk_path; do
        [[ -z "$chk_path" || ! -d "$chk_path" ]] && continue
        if [[ -z "${seen_unmonitored_paths[$chk_path]}" ]]; then
            seen_unmonitored_paths[$chk_path]=1
            unmonitored_list+=("$chk_path")
            ((count_unmonitored++))
            chk_name=$(basename "$chk_path")
            chk_name="${chk_name%.app}"
            ((unmonitored_name_counts[$chk_name]++))
        fi
    done <<< "$unmonitored_paths"
else
    unmonitored_list=()
    count_unmonitored=0
fi

# ==============================================================================
# 7. UI RENDERING
# ==============================================================================

# Prepare script path for buttons
script_path="$(swiftbar_sq_escape "$SCRIPT_FILE")"

# Main Bar Icon
if [[ $update_available -eq 1 ]]; then
    if [[ $total -gt 0 ]]; then
        echo " $total | sfimage=arrow.down.circle.fill color=$COLOR_PURPLE"
    else
        echo " ! | sfimage=arrow.down.circle.fill color=$COLOR_BLUE"
    fi
else
    if [[ $total -gt 0 ]]; then
        echo " $total | sfimage=arrow.triangle.2.circlepath.circle color=$COLOR_WARN"
    elif [[ $count_vulns -gt 0 ]]; then
        echo " | sfimage=exclamationmark.shield color=$COLOR_WARN"
    else
        echo " | sfimage=checkmark.shield"
    fi
fi
echo "---"

# Render Plugin Update Notification
if [[ $update_available -eq 1 ]]; then
    printf "\033[34mPlugin Update Available (Click to Install)\033[0m | sfimage=arrow.down.circle.fill bash='%s' param1=launch_update param2=plugin terminal=false refresh=true ansi=true\n" "$script_path"
    echo "---"
fi

# Show update details
if [[ ${#CONFIG_WARNINGS[@]} -gt 0 ]]; then
    printf "\033[31mConfig Warnings (${#CONFIG_WARNINGS[@]})\033[0m | size=11 sfimage=exclamationmark.triangle sfcolor=$COLOR_WARN ansi=true\n"
    for warning in "${CONFIG_WARNINGS[@]}"; do
        printf "-- \033[31m%s\033[0m | size=10 trim=true ansi=true\n" "$warning"
    done
    echo "---"
fi

if [[ $total -eq 0 ]]; then
    if [[ $update_available -eq 1 ]]; then
        printf "\033[90mLocal apps are up to date\033[0m | size=10 ansi=true\n"
    elif [[ $count_vulns -gt 0 ]]; then
        printf "\033[31mVulnerabilities Detected (No Updates Available)\033[0m | size=10 sfimage=exclamationmark.shield sfcolor=$COLOR_WARN ansi=true\n"
    else
        printf "\033[32mSystem is up to date\033[0m | sfimage=checkmark.shield sfcolor=$COLOR_SUCCESS ansi=true\n"
    fi
    printf "\033[90mLast check: %s\033[0m | size=10 ansi=true\n" "$(date +%H:%M)"
    echo "---"
else
    # System Updates Header (Clickable)
    if [[ $((count_brew + count_mas + count_devtools)) -gt 0 ]]; then
        echo "Update System Apps ($((count_brew + count_mas + count_devtools))) | size=12 sfimage=arrow.triangle.2.circlepath bash='$script_path' param1=launch_update param2=system terminal=false refresh=true"
    fi
    printf "\033[90mLast check: %s\033[0m | size=10 ansi=true\n" "$(date +%H:%M)"
    echo "---"

    if [[ $count_brew -gt 0 ]]; then
        echo "Homebrew ($count_brew): | size=12 sfimage=shippingbox"
        echo "$list_brew" | while read -r line; do
            name=${line%% *}

            old_ver_raw=${${line#*\(}%%\)*}
            new_ver_raw=${line##* }
            old_ver_clean=$(clean_version "$old_ver_raw")
            new_ver_clean=$(clean_version "$new_ver_raw")

            # Determine type: cask (contains !=) or formula
            if [[ "$line" == *"!="* ]]; then
                pkg_type="cask"
                link="https://formulae.brew.sh/cask/$name"
                pkg_icon="square.stack.3d.up"
            else
                pkg_type="brew"
                link="https://formulae.brew.sh/formula/$name"
                pkg_icon="terminal"
            fi

            display_line="$name [$old_ver_clean → $new_ver_clean]"

            echo "$display_line | size=12 font=Monaco sfimage=$pkg_icon href='$link'"
            echo "-- Update $name | bash='$script_path' param1=update_app param2=$pkg_type param3='$name' param4='$name' param5='$old_ver_clean' param6='$new_ver_clean' terminal=false refresh=true sfimage=arrow.down.circle"
            echo "-- Ignore $name | bash='$script_path' param1=ignore_app param2=$pkg_type param3='$name' param4='$name' terminal=false refresh=true sfimage=eye.slash"
        done
        echo "---"
    fi

    if [[ $count_mas -gt 0 ]]; then
        echo "App Store ($count_mas): | size=12 sfimage=bag"
        echo "$list_mas" | while read -r line; do
            app_id=${line%% *}
            # Clean display line: remove ID, clean extra spaces
            display_line=$(echo "$line" | sed -E 's/^[[:space:]]*[0-9]+[[:space:]]+//' | sed -E 's/[[:space:]]{2,}/ /g')

            # Extract app name (remove version info in parentheses)
            app_name=$(echo "$display_line" | sed -E 's/[[:space:]]*\([^)]+\)$//')

            # Extract versions for history logging
            # Format usually: Name (OldVer -> NewVer)
            ver_info=$(echo "$display_line" | sed -E 's/.*\(//; s/\)$//')
            if [[ "$ver_info" == *"->"* ]]; then
                old_ver=${ver_info%% ->*}
                new_ver=${ver_info##*-> }
            else
                old_ver="?"
                new_ver="$ver_info"
            fi

            echo "$display_line | size=12 font=Monaco sfimage=bag"
            # Added param5 and param6 for version logging
            echo "-- Update $app_name | bash='$script_path' param1=update_app param2=mas param3=\"$app_id\" param4=\"$app_name\" param5=\"$old_ver\" param6=\"$new_ver\" terminal=false refresh=true sfimage=arrow.down.circle"
            echo "-- Ignore $app_name | bash='$script_path' param1=ignore_app param2=mas param3=\"$app_id\" param4=\"$app_name\" terminal=false refresh=true sfimage=eye.slash"
        done
        echo "---"
    fi

    # Manual updates for apps often missed by mas CLI (Ghost Apps)
    if [[ $count_manual -gt 0 ]]; then
        echo "Manual Update Required ($count_manual): | size=12 sfimage=exclamationmark.triangle"
        echo "$manual_updates_list" | while IFS='|' read -r name ver_local ver_remote id; do
            if [[ -n "$name" ]]; then
                # Link directs to App Store or web, as these are manual
                echo "-- Update $name ($ver_local -> $ver_remote) | href='macappstore://apps.apple.com/app/id$id' sfimage=arrow.down.circle"
            fi
        done
        echo "---"
    fi

    if [[ $count_macos -gt 0 ]]; then
        echo "macOS Updates ($count_macos): | size=12 sfimage=apple.logo"
        for item in "${macos_updates[@]}"; do
            echo "-- $item | size=12 font=Monaco sfimage=arrow.down.circle bash='$script_path' param1=open_macos_settings terminal=false"
        done
        echo "---"
    fi

    if [[ $count_devtools -gt 0 ]]; then
        echo "Dev Tools ($count_devtools): | size=12 sfimage=hammer"
        echo "$list_devtools" | while IFS='|' read -r dev_mgr dev_pkg dev_old dev_new; do
            [[ -z "$dev_mgr" || -z "$dev_pkg" ]] && continue

            icon="terminal"
            [[ "$dev_mgr" == "npm" ]] && icon="n.square"
            [[ "$dev_mgr" == "pipx" ]] && icon="p.square"
            [[ "$dev_mgr" == "cargo" ]] && icon="c.square"

            echo "$dev_pkg [$dev_old -> $dev_new] | size=12 font=Monaco sfimage=$icon"
            echo "-- Update $dev_pkg | bash='$script_path' param1=update_app param2=$dev_mgr param3='$dev_pkg' param4='$dev_pkg' param5='$dev_old' param6='$dev_new' terminal=false refresh=true sfimage=arrow.down.circle"
            echo "-- Ignore $dev_pkg | bash='$script_path' param1=ignore_app param2=$dev_mgr param3='$dev_pkg' param4='$dev_pkg' terminal=false refresh=true sfimage=eye.slash"
        done
        echo "---"
    fi

fi

if [[ $count_vulns -gt 0 ]]; then
    echo "---"
    echo "High Vulnerabilities Detected ($count_vulns) | size=12 sfimage=exclamationmark.shield"
    echo "-- Run detailed scan | bash='$script_path' param1=launch_update param2=vulns_scan terminal=false refresh=false sfimage=terminal"
    awk -v cw="$COLOR_WARN" -v ci="$COLOR_INFO" '
        /^[^[:space:]]+ \([0-9]/ {
            print "-- " $0 " | color=" cw " size=12 font=Monaco"
        }
        /^(CVE|OSV)-/ {
            id=$1
            print "---- " $0 " | href='\''https://osv.dev/vulnerability/" id "'\'' color=" ci " size=11 font=Monaco trim=true"
        }
    ' "$VULNS_CACHE_FILE"
fi

# Statistics Submenu
echo "---"
echo "Monitored Items ($total_installed) | size=12 sfimage=chart.bar.xaxis"

ignored_casks_list=()
for key in ${(k)IGNORED_APPS_MAP}; do
    [[ "$key" == cask\|* ]] && ignored_casks_list+=("${key#cask|}")
done
ignored_casks="${ignored_casks_list[*]}"

# Casks submenu with versions (Truncated to 20 chars)
echo "-- Apps (Brew Cask) ($count_casks) | color=$COLOR_INFO size=11 sfimage=square.stack.3d.up"
if [[ -n "$raw_casks" ]]; then
    # Pass ignored_casks generated from memory, not file
    echo "$raw_casks" | awk -v q="'" -v sp="$script_path" -v ign="$ignored_casks" -v cd="$COLOR_DISABLED" '{
        token=$1;
        $1="";
        ver=$0;
        gsub(/^[ \t]+|[ \t]+$/, "", ver);
        if (length(ver) > 20) ver = substr(ver, 1, 18) "..";

        is_ignored = (index(" " ign " ", " " token " ") > 0);
        color_str = is_ignored ? " color=" cd " sfimage=eye.slash" : " sfimage=square.stack.3d.up";
        action = is_ignored ? "Unignore" : "Ignore";
        param1 = is_ignored ? "unignore_app" : "ignore_app";
        icon_action = is_ignored ? "eye" : "eye.slash";

        print "---- " token " (" ver ") | href=" q "https://formulae.brew.sh/cask/" token q " size=11 font=Monaco trim=true" color_str;
        print "------ " action " | bash=" q sp q " param1=" param1 " param2=cask param3=" q token q " param4=" q token q " terminal=false refresh=true sfimage=" icon_action;
    }'
fi


pinned_formulae_list=$(brew list --pinned 2>/dev/null | xargs)

# Brew Formulae
echo "-- CLI Tools (Brew Formulae) ($count_formulae) | color=$COLOR_INFO size=11 sfimage=terminal"
if [[ -n "$raw_formulae" ]]; then
    echo "$raw_formulae" | awk -v q="'" -v sp="$script_path" -v ign="$pinned_formulae_list" -v cd="$COLOR_DISABLED" '{
        token=$1;
        $1="";
        ver=$0;
        gsub(/^[ \t]+|[ \t]+$/, "", ver);
        if (length(ver) > 20) ver = substr(ver, 1, 18) "..";

        is_ignored = (index(" " ign " ", " " token " ") > 0);
        color_str = is_ignored ? " color=" cd " sfimage=eye.slash" : " sfimage=terminal";
        action = is_ignored ? "Unignore" : "Ignore";
        param1 = is_ignored ? "unignore_app" : "ignore_app";
        icon_action = is_ignored ? "eye" : "eye.slash";

        print "---- " token " (" ver ") | href=" q "https://formulae.brew.sh/formula/" token q " size=11 font=Monaco trim=true" color_str;
        print "------ " action " | bash=" q sp q " param1=" param1 " param2=brew param3=" q token q " param4=" q token q " terminal=false refresh=true sfimage=" icon_action;
    }'
fi


ignored_mas_list=()
for key in ${(k)IGNORED_APPS_MAP}; do
    [[ "$key" == mas\|* ]] && ignored_mas_list+=("${key#mas|}")
done
ignored_mas="${ignored_mas_list[*]}"

# App Store
if [[ "$MAS_ENABLED" == "1" ]]; then
    echo "-- App Store ($count_mas_installed) | color=$COLOR_INFO size=11 sfimage=bag"
    if [[ -n "$installed_mas" ]]; then
    echo "$installed_mas" | awk -v q="'" -v sp="$script_path" -v ign="$ignored_mas" -v cd="$COLOR_DISABLED" '{
        id=$1;
        $1="";
        name=$0;
        gsub(/^[ \t]+|[ \t]+$/, "", name);

        is_ignored = (index(" " ign " ", " " id " ") > 0);
        color_str = is_ignored ? " color=" cd " sfimage=eye.slash" : " sfimage=bag";
        action = is_ignored ? "Unignore" : "Ignore";
        param1 = is_ignored ? "unignore_app" : "ignore_app";
        icon_action = is_ignored ? "eye" : "eye.slash";

        print "---- " name " | href=" q "https://apps.apple.com/app/id" id q " size=11 font=Monaco trim=true" color_str;
        print "------ " action " | bash=" q sp q " param1=" param1 " param2=mas param3=" q id q " param4=" q name q " terminal=false refresh=true sfimage=" icon_action;
    }'
fi
else
    echo "-- App Store: Disabled | size=11"
fi

if [[ "$DEVTOOLS_ENABLED" == "1" ]]; then
    echo "-- Dev Tools ($count_devtools_installed) | color=$COLOR_INFO size=11 sfimage=hammer"

    ignored_dev_list=()
    for key in ${(k)IGNORED_APPS_MAP}; do
        [[ "$key" == npm\|* || "$key" == pipx\|* || "$key" == cargo\|* ]] && ignored_dev_list+=("${key}")
    done
    ignored_dev_str="${ignored_dev_list[*]}"

    if [[ -n "$installed_npm" ]]; then
        echo "$installed_npm" | awk -v q="'" -v sp="$script_path" -v ign="$ignored_dev_str" -v cd="$COLOR_DISABLED" '{
            name=$1; ver=$2;

            is_ignored = (index(" " ign " ", " npm|" name " ") > 0);
            color_str = is_ignored ? " color=" cd " sfimage=eye.slash" : " sfimage=n.square";
            action = is_ignored ? "Unignore" : "Ignore";
            param1 = is_ignored ? "unignore_app" : "ignore_app";
            icon_action = is_ignored ? "eye" : "eye.slash";

            print "---- " name " (" ver ") | href=" q "https://www.npmjs.com/package/" name q " size=11 font=Monaco trim=true" color_str;
            print "------ " action " | bash=" q sp q " param1=" param1 " param2=npm param3=" q name q " param4=" q name q " terminal=false refresh=true sfimage=" icon_action;
        }'
    fi

    if [[ -n "$installed_pipx" ]]; then
        echo "$installed_pipx" | awk -v q="'" -v sp="$script_path" -v ign="$ignored_dev_str" -v cd="$COLOR_DISABLED" '{
            name=$1; ver=$2;

            is_ignored = (index(" " ign " ", " pipx|" name " ") > 0);
            color_str = is_ignored ? " color=" cd " sfimage=eye.slash" : " sfimage=p.square";
            action = is_ignored ? "Unignore" : "Ignore";
            param1 = is_ignored ? "unignore_app" : "ignore_app";
            icon_action = is_ignored ? "eye" : "eye.slash";

            print "---- " name " (" ver ") | href=" q "https://pypi.org/project/" name q " size=11 font=Monaco trim=true" color_str;
            print "------ " action " | bash=" q sp q " param1=" param1 " param2=pipx param3=" q name q " param4=" q name q " terminal=false refresh=true sfimage=" icon_action;
        }'
    fi

    if [[ -n "$installed_cargo" ]]; then
        echo "$installed_cargo" | awk -v q="'" -v sp="$script_path" -v ign="$ignored_dev_str" -v cd="$COLOR_DISABLED" '{
            name=$1; ver=$2;

            is_ignored = (index(" " ign " ", " cargo|" name " ") > 0);
            color_str = is_ignored ? " color=" cd " sfimage=eye.slash" : " sfimage=c.square";
            action = is_ignored ? "Unignore" : "Ignore";
            param1 = is_ignored ? "unignore_app" : "ignore_app";
            icon_action = is_ignored ? "eye" : "eye.slash";

            print "---- " name " (" ver ") | href=" q "https://crates.io/crates/" name q " size=11 font=Monaco trim=true" color_str;
            print "------ " action " | bash=" q sp q " param1=" param1 " param2=cargo param3=" q name q " param4=" q name q " terminal=false refresh=true sfimage=" icon_action;
        }'
    fi
else
    echo "-- Dev Tools: Disabled | size=11"
fi

if [[ $count_unmonitored -gt 0 ]]; then
    echo "Unmonitored Apps ($count_unmonitored) | size=12 sfimage=app.dashed"
    typeset -A seen_parent_per_name
    for u_path in "${unmonitored_list[@]}"; do
        u_filename=$(basename "$u_path")
        u_name="${u_filename%.app}"

        display_name="$u_name"
        if (( GLOBAL_APP_NAME_COUNTS[$u_name] > 1 )); then
            parent_name=$(basename "$(dirname "$u_path")")
            parent_key="${u_name}|${parent_name}"
            ((seen_parent_per_name[$parent_key]++))

            if (( seen_parent_per_name[$parent_key] > 1 )); then
                display_name="$u_name — $parent_name (${seen_parent_per_name[$parent_key]})"
            else
                display_name="$u_name — $parent_name"
            fi
        fi

        safe_path=$(swiftbar_sq_escape "$u_path")
        safe_name=$(swiftbar_sq_escape "$display_name")

        echo "-- $display_name | size=11 font=Monaco color=$COLOR_INFO sfimage=app trim=true"
        echo "---- Show in Finder | bash='$script_path' param1=reveal_app param2='$safe_path' terminal=false sfimage=folder"
        echo "---- Skip $display_name | bash='$script_path' param1=skip_unmonitored param2='$safe_path' param3='$safe_name' terminal=false refresh=true sfimage=eye.slash"
    done
fi

echo "History | size=12 sfimage=clock.arrow.circlepath"

# Render the menus
echo "-- Past 7 days ($count_7d updates) | color=$COLOR_INFO size=11 sfimage=calendar"
echo -n "$history_7d"
echo "-- Past 30 days ($count_30d updates) | color=$COLOR_INFO size=11 sfimage=calendar.badge.clock"
echo -n "$history_30d"

# Footer & Controls
echo "---"
if [[ $total -gt 0 || $update_available -eq 1 ]]; then
    echo "Update Everything | bash='$script_path' param1=launch_update param2=all terminal=false refresh=true sfimage=arrow.triangle.2.circlepath.circle"
else
    echo "Update Everything | sfimage=checkmark.circle"
fi

echo "Refresh Now | bash='$script_path' param1=refresh_now terminal=false sfimage=arrow.clockwise"

echo "---"
echo "Preferences | sfimage=gearshape"

echo "-- Change Update Frequency | bash='$script_path' param1=change_interval terminal=false refresh=true sfimage=hourglass"
echo "-- Change Terminal App | bash='$script_path' param1=change_terminal terminal=false refresh=false sfimage=terminal"

echo "-----"

# Autostart Logic check (Configuration based for performance)
if [[ "${AUTOSTART:-0}" == "1" ]]; then
    as_label="Disable Autostart"
    as_icon="autostartstop.slash"
else
    as_label="Enable Autostart"
    as_icon="autostartstop"
fi
echo "-- $as_label | bash='$script_path' param1=toggle_autostart terminal=false refresh=true sfimage=$as_icon"

# App Store Toggle Logic
if [[ "$MAS_ENABLED" == "1" ]]; then
    MAS_ICON="bag.fill"
    MAS_LABEL="Disable App Store Updates"
else
    MAS_ICON="bag"
    MAS_LABEL="Enable App Store Updates"
fi
echo "-- $MAS_LABEL | bash='$script_path' param1=toggle_mas terminal=false refresh=true sfimage=$MAS_ICON"

if [[ "$MACOS_ENABLED" == "1" ]]; then
    MACOS_ICON="apple.logo"
    MACOS_LABEL="Disable macOS Updates"
    MACOS_COLOR=""
else
    MACOS_ICON="apple.logo"
    MACOS_LABEL="Enable macOS Updates"
    MACOS_COLOR="color=$COLOR_DISABLED "
fi
echo "-- $MACOS_LABEL | ${MACOS_COLOR}bash='$script_path' param1=toggle_macos terminal=false refresh=false sfimage=$MACOS_ICON"

if [[ "$DEVTOOLS_ENABLED" == "1" ]]; then
    DEV_ICON="hammer.fill"
    DEV_LABEL="Disable Dev Tools Updates"
else
    DEV_ICON="hammer"
    DEV_LABEL="Enable Dev Tools Updates"
fi
echo "-- $DEV_LABEL | bash='$script_path' param1=toggle_devtools terminal=false refresh=true sfimage=$DEV_ICON"

if [[ "${GLOBAL_REFRESH:-1}" == "1" ]]; then
    refresh_label="Disable Global Refresh"
    refresh_icon="arrow.triangle.2.circlepath.circle.fill"
else
    refresh_label="Enable Global Refresh"
    refresh_icon="arrow.triangle.2.circlepath.circle"
fi
echo "-- $refresh_label | bash='$script_path' param1=toggle_refresh terminal=false refresh=false sfimage=$refresh_icon"

echo "-----"

echo "-- Rescan & Migrate Apps | bash='$script_path' param1=launch_setup terminal=false refresh=false sfimage=arrow.triangle.2.circlepath"

typeset -a skipped_list
if [[ -f "$APP_DIR/skip_unmonitored.conf" && -s "$APP_DIR/skip_unmonitored.conf" ]]; then
    typeset -A seen_skipped_paths
    typeset -A skipped_name_counts

    while IFS= read -r s_path; do
        [[ -z "$s_path" || ! -d "$s_path" ]] && continue
        if [[ -z "${seen_skipped_paths[$s_path]}" ]]; then
            seen_skipped_paths[$s_path]=1
            skipped_list+=("$s_path")
            s_name=$(basename "$s_path")
            s_name="${s_name%.app}"
            ((skipped_name_counts[$s_name]++))
        fi
    done < "$APP_DIR/skip_unmonitored.conf"
fi

if (( ${#skipped_list[@]} > 0 )); then
    echo "-- Manage Skipped Apps (${#skipped_list[@]}) | sfimage=app.dashed"

    typeset -A seen_skipped_parent_per_name
    for s_path in "${skipped_list[@]}"; do
        s_filename=$(basename "$s_path")
        s_name="${s_filename%.app}"

        display_s_name="$s_name"
        if (( GLOBAL_APP_NAME_COUNTS[$s_name] > 1 )); then
            parent_name=$(basename "$(dirname "$s_path")")
            parent_key="${s_name}|${parent_name}"
            ((seen_skipped_parent_per_name[$parent_key]++))

            if (( seen_skipped_parent_per_name[$parent_key] > 1 )); then
                display_s_name="$s_name — $parent_name (${seen_skipped_parent_per_name[$parent_key]})"
            else
                display_s_name="$s_name — $parent_name"
            fi
        fi

        safe_s_path=$(swiftbar_sq_escape "$s_path")
        safe_s_name=$(swiftbar_sq_escape "$display_s_name")

        echo "---- $display_s_name | size=11 font=Monaco color=$COLOR_INFO sfimage=app trim=true"
        echo "------ Show in Finder | bash='$script_path' param1=reveal_app param2='$safe_s_path' terminal=false sfimage=folder"
        echo "------ Unskip | bash='$script_path' param1=unskip_unmonitored param2='$safe_s_path' param3='$safe_s_name' terminal=false refresh=true sfimage=eye"
    done
else
    echo "-- Manage Skipped Apps (Empty) | sfimage=app.dashed"
fi

# Re-check pinned items to ensure variable is valid in this scope
pinned_list=$(brew list --pinned 2>/dev/null)
has_ignored=false
[[ -n "$pinned_list" ]] && has_ignored=true
# Check memory map instead of file size
[[ ${#IGNORED_APPS_MAP} -gt 0 ]] && has_ignored=true

if [[ "$has_ignored" == "true" ]]; then
    local pinned_count=0
    [[ -n "$pinned_list" ]] && pinned_count=$(echo -n "$pinned_list" | grep -c -- '[^[:space:]]' || true)
    local total_ignored=$(( pinned_count + ${#IGNORED_APPS_MAP} ))

    echo "-- Manage Ignored Apps ($total_ignored) | sfimage=eye.slash"

    # List Pinned Brew Formulae
    if [[ -n "$pinned_list" ]]; then
        echo "---- Formulae (Pinned) | size=11"
        echo "$pinned_list" | while read -r pin_name; do
             echo "----   $pin_name | size=11 font=Monaco color=$COLOR_INFO sfimage=terminal trim=true"
             echo "------   Unignore | bash='$script_path' param1=unignore_app param2=brew param3='$pin_name' param4='$pin_name' terminal=false refresh=true sfimage=eye"
        done
    fi

    # OPTIMIZED: Generate Cask and Mas lists from memory map
    typeset -a sorted_keys
    sorted_keys=("${(@k)IGNORED_APPS_MAP}")
    sorted_keys=("${(@o)sorted_keys}")

    local menu_casks=""
    local menu_mas=""
    local menu_dev=""

    for key in "${sorted_keys[@]}"; do
        local ig_type="${key%%|*}"
        local ig_id="${key#*|}"

        local item_icon="terminal"
        [[ "$ig_type" == "cask" ]] && item_icon="square.stack.3d.up"
        [[ "$ig_type" == "mas" ]] && item_icon="bag"
        [[ "$ig_type" == "npm" ]] && item_icon="n.square"
        [[ "$ig_type" == "pipx" ]] && item_icon="p.square"
        [[ "$ig_type" == "cargo" ]] && item_icon="c.square"

        # Get name stored in map value
        local display_name="${IGNORED_APPS_MAP[$key]}"
        # Fallback for safety
        [[ -z "$display_name" ]] && display_name="$ig_id"

        # Single line definition to prevent indentation bugs
        safe_name=$(swiftbar_sq_escape "$display_name")
        local item="----   $display_name | size=11 font=Monaco color=$COLOR_INFO sfimage=$item_icon trim=true"$'\n'"------   Unignore | bash='$script_path' param1=unignore_app param2=$ig_type param3=\"$ig_id\" param4=\"$display_name\" terminal=false refresh=true sfimage=eye"

        if [[ "$ig_type" == "cask" ]]; then
            menu_casks+="$item"$'\n'
        elif [[ "$ig_type" == "mas" ]]; then
            menu_mas+="$item"$'\n'
        elif [[ "$ig_type" == "npm" || "$ig_type" == "pipx" || "$ig_type" == "cargo" ]]; then
            menu_dev+="$item"$'\n'
        fi
    done

    # Use echo -n strictly because $item already contains newlines
    if [[ -n "$menu_casks" ]]; then
        echo "---- Casks (Ignored) | size=11"
        echo -n "$menu_casks"
    fi

    if [[ -n "$menu_mas" ]]; then
        echo "---- App Store (Ignored) | size=11"
        echo -n "$menu_mas"
    fi

    if [[ -n "$menu_dev" ]]; then
        echo "---- Dev Tools (Ignored) | size=11"
        echo -n "$menu_dev"
    fi
else
    echo "-- Manage Ignored Apps (Empty) | sfimage=eye.slash"
fi

echo "-----"

# Branch selection menu item
CURRENT_CHANNEL="Stable"
BRANCH_ICON="network"

if [[ "$UPDATE_BRANCH" == "develop" ]]; then
    CURRENT_CHANNEL="Beta/Dev"
    BRANCH_ICON="hammer.fill"
fi

echo "-- Change Channel (Current: $CURRENT_CHANNEL) | bash='$script_path' param1=change_branch terminal=false refresh=true sfimage=$BRANCH_ICON"
echo "-- Check for Plugin Update | bash='$script_path' param1=check_updates terminal=false refresh=true sfimage=sparkles"
echo "-- About | bash='$script_path' param1=about_dialog terminal=false sfimage=info.circle"

echo "---"
echo "Quit | bash='osascript' param1=-e param2='quit app \"SwiftBar\"' terminal=false sfimage=power"