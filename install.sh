#!/usr/bin/env bash
#
# RackBuilder for LibreNMS — installer / updater / uninstaller
#
#   Install or update (one line):
#     curl -fsSL https://raw.githubusercontent.com/darkfritz2/RackBuilder-Plugin-for-Librenms/main/install.sh | sudo bash
#
#   Uninstall:
#     sudo bash /opt/librenms/app/Plugins/RackBuilder/install.sh --uninstall
#
#   Repair (re-register the files that are already installed, no download):
#     sudo bash /opt/librenms/app/Plugins/RackBuilder/install.sh
#
# Safe to run again at any time. It never edits LibreNMS's own files: the API routes and the
# database migration ship as a small Composer package that `lnms plugin:add` installs, and
# LibreNMS's daily.sh re-installs it after every update.
#
# Environment overrides:
#   LIBRENMS_DIR     LibreNMS location (default: detected, usually /opt/librenms)
#   LIBRENMS_USER    LibreNMS system user (default: owner of the LibreNMS directory)
#   RACKBUILDER_REF  branch or tag to download (default: main)

set -euo pipefail

REPO="darkfritz2/RackBuilder-Plugin-for-Librenms"
PLUGIN_NAME="RackBuilder"
PACKAGE="local/librenms-rackbuilder"
PACKAGE_VERSION="1.0.0"
REPO_KEY="rackbuilder"
MIN_PHP="8.2"

# Everything runs inside main(), called on the last line, so that `curl ... | bash` only starts
# once the whole script has been downloaded.
main() {
    local c_ok='' c_warn='' c_err='' c_dim='' c_off=''
    if [ -t 1 ]; then
        c_ok=$'\e[32m'; c_warn=$'\e[33m'; c_err=$'\e[31m'; c_dim=$'\e[2m'; c_off=$'\e[0m'
    fi
    step() { printf '\n%s==>%s %s\n' "$c_ok" "$c_off" "$*"; }
    info() { printf '    %s\n' "$*"; }
    warn() { printf '    %sWARNING:%s %s\n' "$c_warn" "$c_off" "$*"; }
    die()  { printf '\n%sERROR:%s %s\n' "$c_err" "$c_off" "$*" >&2; exit 1; }

    local mode="install"
    case "${1:-}" in
        ""|--install)  mode="install" ;;
        --uninstall)   mode="uninstall" ;;
        -h|--help)
            cat <<EOF
RackBuilder for LibreNMS

  Install or update:  curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | sudo bash
  Uninstall:          sudo bash <librenms>/app/Plugins/$PLUGIN_NAME/install.sh --uninstall
  Repair:             sudo bash <librenms>/app/Plugins/$PLUGIN_NAME/install.sh

Environment: LIBRENMS_DIR, LIBRENMS_USER, RACKBUILDER_REF (branch or tag, default: main)
EOF
            exit 0 ;;
        *)  die "Unknown option '$1' (use --help)" ;;
    esac

    [ "$(id -u)" -eq 0 ] || die "Please run as root (pipe into 'sudo bash', or use 'sudo bash install.sh')."

    # ------------------------------------------------------------------------
    # Where are we, and where is LibreNMS?
    # ------------------------------------------------------------------------
    # script_dir is empty when the script is piped in (curl ... | bash).
    local script_dir=""
    if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
        script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
    fi

    local librenms_dir="${LIBRENMS_DIR:-}"
    if [ -z "$librenms_dir" ]; then
        if [ -n "$script_dir" ] && [ -f "$script_dir/../../../lnms" ]; then
            librenms_dir="$(cd "$script_dir/../../.." && pwd -P)"
        else
            librenms_dir="/opt/librenms"
        fi
    fi
    [ -d "$librenms_dir" ] && librenms_dir="$(cd "$librenms_dir" && pwd -P)"
    [ -f "$librenms_dir/lnms" ] && [ -f "$librenms_dir/artisan" ] \
        || die "LibreNMS not found at $librenms_dir. Set LIBRENMS_DIR=/path/to/librenms and run again."
    [ -f "$librenms_dir/app/Plugins/Hooks/PageHook.php" ] \
        || die "This LibreNMS is too old for RackBuilder (no app/Plugins/Hooks). Update LibreNMS first."

    local plugin_dir="$librenms_dir/app/Plugins/$PLUGIN_NAME"

    local librenms_user="${LIBRENMS_USER:-$(stat -c %U "$librenms_dir/lnms")}"
    id "$librenms_user" >/dev/null 2>&1 || die "User '$librenms_user' does not exist (set LIBRENMS_USER)."
    local librenms_group user_home
    librenms_group="$(id -gn "$librenms_user")"
    user_home="$(getent passwd "$librenms_user" | cut -d: -f6)"

    # Run a command as the LibreNMS user, with that user's HOME (composer keeps its global config
    # there, and daily.sh runs as the same user, so both must see the same config).
    # stdin is closed so nothing can swallow the script when it is piped in.
    as_user() {
        if command -v sudo >/dev/null 2>&1; then
            sudo -u "$librenms_user" -H "$@" </dev/null
        else
            runuser -u "$librenms_user" -- env HOME="$user_home" "$@" </dev/null
        fi
    }
    composer() { as_user php "$librenms_dir/scripts/composer_wrapper.php" --no-interaction "$@"; }

    restart_php_fpm() {
        local units unit
        command -v systemctl >/dev/null 2>&1 || { warn "systemctl not found. Restart PHP-FPM / your web server manually."; return 0; }
        units="$(systemctl list-units --type=service --state=running --no-legend --plain 'php*fpm*' 2>/dev/null | awk '{print $1}' || true)"
        if [ -z "$units" ]; then
            warn "No running PHP-FPM service found. Restart PHP-FPM / your web server manually so it loads the new files."
            return 0
        fi
        for unit in $units; do
            systemctl restart "$unit" && info "Restarted $unit"
        done
    }

    cd "$librenms_dir"
    printf '%sRackBuilder %s — LibreNMS at %s (user: %s)%s\n' "$c_dim" "$mode" "$librenms_dir" "$librenms_user" "$c_off"

    # ------------------------------------------------------------------------
    # uninstall
    # ------------------------------------------------------------------------
    if [ "$mode" = "uninstall" ]; then
        step "Removing the Composer package"
        if [ -f composer.plugins.json ] && grep -q "\"$PACKAGE\"" composer.plugins.json; then
            as_user ./lnms plugin:remove "$PACKAGE"
        else
            info "Not installed — skipping"
        fi

        step "Removing the Composer repository entry"
        composer config --global --unset "repositories.$REPO_KEY" || true

        step "Removing the plugin files"
        rm -rf "$plugin_dir"
        info "Removed $plugin_dir"

        step "Clearing caches"
        as_user php artisan optimize:clear >/dev/null
        restart_php_fpm

        cat <<EOF

${c_ok}RackBuilder has been removed.${c_off}

  Your rack data is still in the database (tables rack_builder_racks, rack_builder_servers,
  rack_builder_nodes). Drop them yourself if you no longer need them.
EOF
        exit 0
    fi

    # ------------------------------------------------------------------------
    # install / update
    # ------------------------------------------------------------------------
    step "Checking requirements"
    as_user php -r "exit(version_compare(PHP_VERSION, '$MIN_PHP', '>=') ? 0 : 1);" \
        || die "PHP $MIN_PHP or newer is required (found $(php -r 'echo PHP_VERSION;'))."
    info "PHP $(as_user php -r 'echo PHP_VERSION;'), LibreNMS $(as_user ./lnms --version 2>/dev/null | awk '{print $NF}' || echo unknown)"

    step "Getting the plugin files"
    local src="" tmp=""
    if [ -n "$script_dir" ] && [ "$script_dir" = "$plugin_dir" ]; then
        info "Using the files already in $plugin_dir (repair). To update, run the one-line installer."
    elif [ -n "$script_dir" ] && [ -f "$script_dir/rackbuilder-plugin/Menu.php" ]; then
        src="$script_dir"
        info "Using the local checkout at $src"
    else
        local ref="${RACKBUILDER_REF:-main}"
        local url="${RACKBUILDER_ARCHIVE_URL:-https://github.com/$REPO/archive/$ref.tar.gz}"
        command -v tar >/dev/null 2>&1 || die "'tar' is required."
        tmp="$(mktemp -d)"
        # shellcheck disable=SC2064
        trap "rm -rf '$tmp'" EXIT
        info "Downloading $url"
        if command -v curl >/dev/null 2>&1; then
            curl -fsSL "$url" -o "$tmp/src.tar.gz" || die "Download failed."
        elif command -v wget >/dev/null 2>&1; then
            wget -q "$url" -O "$tmp/src.tar.gz" || die "Download failed."
        else
            die "Neither curl nor wget is installed."
        fi
        mkdir "$tmp/src"
        tar -xzf "$tmp/src.tar.gz" -C "$tmp/src" --strip-components=1 || die "Could not unpack the download."
        src="$tmp/src"
    fi

    if [ -n "$src" ]; then
        [ -f "$src/rackbuilder-plugin/Menu.php" ] && [ -f "$src/rackbuilder-plugin/package/composer.json" ] \
            || die "The plugin files are incomplete (no rackbuilder-plugin/ folder in $src)."
        # Stage next to the target under a dot-name (LibreNMS ignores it), then swap in one move.
        local stage="$librenms_dir/app/Plugins/.$PLUGIN_NAME.new.$$"
        rm -rf "$stage"
        cp -R "$src/rackbuilder-plugin" "$stage"
        cp "$src/install.sh" "$stage/install.sh"
        [ -f "$src/LICENSE" ] && cp "$src/LICENSE" "$stage/LICENSE"
        rm -rf "$plugin_dir"
        mv "$stage" "$plugin_dir"
        info "Installed to $plugin_dir"
    fi
    [ -f "$plugin_dir/Menu.php" ] && [ -f "$plugin_dir/package/composer.json" ] \
        || die "Plugin files are missing from $plugin_dir. Run the one-line installer to download them."

    step "Checking for an older manual install"
    if grep -q 'RackBuilder' bootstrap/providers.php 2>/dev/null; then
        if as_user git ls-files --error-unmatch bootstrap/providers.php >/dev/null 2>&1; then
            as_user git checkout -- bootstrap/providers.php
            info "Restored LibreNMS's original bootstrap/providers.php (updates won't conflict any more)"
        else
            sed -i '/RackBuilder/d' bootstrap/providers.php
            info "Removed the RackBuilder line from bootstrap/providers.php"
        fi
    else
        info "bootstrap/providers.php is clean"
    fi
    if [ -d "$plugin_dir/Providers" ]; then
        rm -rf "$plugin_dir/Providers"
        info "Removed the old Providers/ folder (replaced by package/)"
    fi

    step "Fixing file ownership and permissions"
    chown -R "$librenms_user:$librenms_group" "$plugin_dir"
    chmod -R u+rwX,go+rX "$plugin_dir"
    info "Owner set to $librenms_user:$librenms_group"
    if command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled && command -v restorecon >/dev/null 2>&1; then
        restorecon -RF "$plugin_dir"
        info "SELinux labels restored"
    fi
    # Keep LibreNMS's git tree clean (validate.php / daily.sh) without touching tracked files.
    if [ -d .git ] && ! grep -qxF "/app/Plugins/$PLUGIN_NAME/" .git/info/exclude 2>/dev/null; then
        as_user sh -c "mkdir -p .git/info && echo '/app/Plugins/$PLUGIN_NAME/' >> .git/info/exclude" || true
    fi

    step "Registering the package location with Composer"
    composer config --global "repositories.$REPO_KEY" \
        "{\"type\":\"path\",\"url\":\"$plugin_dir/package\",\"options\":{\"symlink\":true}}"
    info "$PACKAGE -> $plugin_dir/package"

    step "Installing the package with lnms plugin:add"
    [ -f composer.plugins.json ] || as_user sh -c 'echo "{}" > composer.plugins.json'
    if grep -q "\"$PACKAGE\"" composer.plugins.json && [ -e "vendor/$PACKAGE/composer.json" ]; then
        info "Already installed"
    else
        as_user ./lnms plugin:add "$PACKAGE" "$PACKAGE_VERSION"
    fi

    step "Creating database tables (if needed)"
    as_user php artisan migrate --force

    step "Clearing caches"
    as_user php artisan optimize:clear >/dev/null
    info "Done"
    restart_php_fpm

    step "Verifying"
    local routes
    routes="$(as_user php -r '
        chdir($argv[1]);
        require "vendor/autoload.php";
        $app = require "bootstrap/app.php";
        $app->make(Illuminate\Contracts\Console\Kernel::class)->bootstrap();
        $n = 0;
        foreach (app("router")->getRoutes() as $r) { if (str_starts_with($r->uri(), "plugin/RackBuilder/api/")) $n++; }
        echo $n;
    ' "$librenms_dir" 2>/dev/null || echo 0)"
    case "$routes" in ''|*[!0-9]*) routes=0 ;; esac
    if [ "$routes" -gt 0 ]; then
        info "$routes API routes registered"
    else
        die "The RackBuilder API routes are not registered. Check $librenms_dir/logs/librenms.log for errors."
    fi

    cat <<EOF

${c_ok}RackBuilder is installed.${c_off}

  Open LibreNMS and choose  Overview -> Plugins -> RackBuilder.

  - LibreNMS updates (daily.sh) re-install the package automatically; nothing to redo.
  - To update RackBuilder, run the one-line installer again:
      curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | sudo bash
  - To uninstall:  sudo bash $plugin_dir/install.sh --uninstall
EOF
}

main "$@"
