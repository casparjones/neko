#!/usr/bin/env bash
# mao — a friendly wrapper around paru for Arch Linux.
# https://github.com/casparjones/mao

set -o pipefail

readonly MAO_VERSION="0.1.10"
readonly MAO_REPO="https://github.com/casparjones/mao"
readonly MAO_HOMEPAGE="https://casparjones.github.io/mao/"
# GitHub contents API (raw media type) bypasses the raw.githubusercontent.com
# CDN cache, which can serve a stale file for several minutes after a push.
readonly MAO_REPO_API="https://api.github.com/repos/casparjones/mao/contents"

# ---------------------------------------------------------------------------
# Colors — respect NO_COLOR and only colorize on a real TTY.
# ---------------------------------------------------------------------------
if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]] && [[ "${TERM:-}" != "dumb" ]]; then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_BLUE=$'\033[34m'
    C_MAGENTA=$'\033[35m'
    C_CYAN=$'\033[36m'
else
    C_RESET='' C_BOLD='' C_DIM=''
    C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_MAGENTA='' C_CYAN=''
fi

# ---------------------------------------------------------------------------
# Output helpers
# ---------------------------------------------------------------------------
die() {
    printf '%smaomao:%s %s\n' "${C_RED}${C_BOLD}" "${C_RESET}" "$*" >&2
    exit 1
}

warn() {
    printf '%smaomao:%s %s\n' "${C_YELLOW}" "${C_RESET}" "$*" >&2
}

info() {
    printf '%smaomao:%s %s\n' "${C_CYAN}" "${C_RESET}" "$*" >&2
}

require_paru() {
    if ! command -v paru >/dev/null 2>&1; then
        die "paru is not installed.
  Install it from the AUR:
    sudo pacman -S --needed base-devel git
    git clone https://aur.archlinux.org/paru.git /tmp/paru
    cd /tmp/paru && makepkg -si"
    fi
}

is_garuda() {
    case "${MAO_IS_GARUDA:-}" in
        0) return 1 ;;
        1) return 0 ;;
    esac
    command -v garuda-update >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# Extra package systems — only ever touched when their tool is installed.
# pacman/AUR remains mao's core; these run alongside it.
# ---------------------------------------------------------------------------
has_flatpak() { command -v flatpak >/dev/null 2>&1; }
has_snap()    { command -v snap >/dev/null 2>&1; }

# Count pending updates so `mao outdated` reports the whole picture, not just
# what pacman knows about.
flatpak_outdated() {
    has_flatpak || return 0
    flatpak remote-ls --updates 2>/dev/null
}

snap_outdated() {
    has_snap || return 0
    # `snap refresh --list` prints a header line plus one line per update, and
    # "All snaps up to date." when there is nothing to do.
    snap refresh --list 2>/dev/null | sed '/^Name[[:space:]]/d; /All snaps up to date/d'
}

# ---------------------------------------------------------------------------
# Logo, help, version
# ---------------------------------------------------------------------------
print_logo() {
    printf '%s   /\_/\   %s%smaomao%s %sv%s%s\n' \
        "${C_MAGENTA}" "${C_RESET}" "${C_BOLD}" "${C_RESET}" "${C_DIM}" "${MAO_VERSION}" "${C_RESET}"
    printf '%s  ( ^.^ )  %s%sparu, but friendlier%s\n' \
        "${C_MAGENTA}" "${C_RESET}" "${C_DIM}" "${C_RESET}"
    printf '%s   > ~ <   %s\n' "${C_MAGENTA}" "${C_RESET}"
}

print_help() {
    print_logo
    cat <<EOF

${C_BOLD}USAGE${C_RESET}
  mao <command> [args...]
  mao <paru-flags...>          ${C_DIM}# unknown args are passed to paru${C_RESET}

${C_BOLD}COMMANDS${C_RESET}
  ${C_GREEN}update${C_RESET}              Update system + AUR          ${C_DIM}(paru -Syu)${C_RESET}
                      ${C_DIM}…then flatpak & snap, if installed${C_RESET}
                      ${C_DIM}skip with --no-flatpak / --no-snap / --only-pacman${C_RESET}
  ${C_GREEN}update-db${C_RESET}           Refresh package database     ${C_DIM}(paru -Syy)${C_RESET}
  ${C_GREEN}install${C_RESET} <pkg...>    Install package(s)           ${C_DIM}(paru -S)${C_RESET}
  ${C_GREEN}remove${C_RESET} <pkg...>     Remove pkg + deps + configs  ${C_DIM}(paru -Rns)${C_RESET}
  ${C_GREEN}search${C_RESET} <query>      Search repos and AUR         ${C_DIM}(paru -Ss)${C_RESET}
  ${C_GREEN}info${C_RESET} <pkg>          Show package details         ${C_DIM}(paru -Si)${C_RESET}
  ${C_GREEN}list${C_RESET}                Explicitly installed pkgs    ${C_DIM}(paru -Qe)${C_RESET}
  ${C_GREEN}list-all${C_RESET}            All installed packages       ${C_DIM}(paru -Q)${C_RESET}
  ${C_GREEN}owns${C_RESET} <file>         Which package owns <file>    ${C_DIM}(paru -Qo)${C_RESET}
  ${C_GREEN}files${C_RESET} <pkg>         Files belonging to <pkg>     ${C_DIM}(paru -Ql)${C_RESET}
  ${C_GREEN}orphans${C_RESET}             List orphaned packages       ${C_DIM}(paru -Qtdq)${C_RESET}
  ${C_GREEN}clean${C_RESET}               Clean package cache          ${C_DIM}(paru -Sc)${C_RESET}
  ${C_GREEN}clean-all${C_RESET}           Empty package cache          ${C_DIM}(paru -Scc)${C_RESET}
  ${C_GREEN}autoremove${C_RESET} [--no-info] Remove orphans             ${C_DIM}(paru -Rns \$(paru -Qtdq))${C_RESET}
  ${C_GREEN}outdated${C_RESET}            Show available updates       ${C_DIM}(paru -Qu + flatpak/snap)${C_RESET}
  ${C_GREEN}flatpaks${C_RESET}            System vs. per-user flatpaks, with a recommendation
  ${C_GREEN}flatpak-to-user${C_RESET}     Move system flatpaks to a per-user install
                      ${C_DIM}preview first with --dry-run, skip the prompt with -y${C_RESET}
  ${C_GREEN}help${C_RESET}                Show this help
  ${C_GREEN}version${C_RESET}             Show mao & paru version
  ${C_GREEN}system update${C_RESET}       Update mao itself to the latest version
  ${C_GREEN}system uninstall${C_RESET}    Remove mao, mao-tray & completions

${C_BOLD}PASSTHROUGH${C_RESET}
  Anything that isn't a known subcommand is forwarded to paru 1:1:
    mao -Syu            → paru -Syu
    mao -Qi firefox     → paru -Qi firefox

  The only flag mao intercepts is ${C_BOLD}-v${C_RESET}/${C_BOLD}--version${C_RESET}, which shows both
  mao's and paru's version.

${C_BOLD}MORE${C_RESET}
  Homepage: ${C_BLUE}${MAO_HOMEPAGE}${C_RESET}
  Source:   ${C_BLUE}${MAO_REPO}${C_RESET}
EOF
}

print_version() {
    print_logo
    printf '\n'
    if command -v paru >/dev/null 2>&1; then
        paru -V | head -n1
    fi
}

# ---------------------------------------------------------------------------
# Commands that need a bit more than a simple paru invocation
# ---------------------------------------------------------------------------
cmd_update() {
    local do_flatpak=1 do_snap=1
    local -a paru_args=()

    # mao's own flags are filtered out here so they never reach paru.
    local arg
    for arg in "$@"; do
        case "$arg" in
            --no-flatpak) do_flatpak=0 ;;
            --no-snap)    do_snap=0 ;;
            --only-pacman) do_flatpak=0; do_snap=0 ;;
            *)            paru_args+=("$arg") ;;
        esac
    done

    sudo -v || die "sudo authentication failed"
    if is_garuda; then
        local answer=""
        if [[ -t 0 ]]; then
            printf '%smaomao:%s Garuda detected. Run %sgaruda-update%s first? [Y/n] ' \
                "${C_CYAN}" "${C_RESET}" "${C_BOLD}" "${C_RESET}" >&2
        fi
        IFS= read -r answer 2>/dev/null || answer=""
        case "${answer,,}" in
            ""|y|yes)
                info "Running garuda-update…"
                garuda-update || die "garuda-update failed"
                ;;
        esac
    fi

    info "updating system and AUR packages → paru -Syu"
    # No exec here any more — flatpak and snap still want their turn afterwards.
    paru -Syu "${paru_args[@]}" || die "paru -Syu failed"

    if [[ "$do_flatpak" -eq 1 ]] && has_flatpak; then
        info "updating flatpaks → flatpak update"
        flatpak update || warn "flatpak update failed — continuing"
    fi

    if [[ "$do_snap" -eq 1 ]] && has_snap; then
        info "updating snaps → snap refresh"
        sudo snap refresh || warn "snap refresh failed — continuing"
    fi
}

flatpak_apps() {
    # $1 = --system | --user ; app IDs only, runtimes excluded
    flatpak list "$1" --app --columns=application 2>/dev/null | grep -v '^$' || true
}

# app -> origin remote. Read from --columns (machine-readable and not localized);
# `flatpak info` labels are translated, so they must not be parsed.
flatpak_origin() {
    flatpak list --system --app --columns=application,origin 2>/dev/null \
        | awk -v a="$1" -F'\t' '$1==a {print $2; exit}'
}

# URL of a system remote, or empty. Sideloaded apps (installed from a .flatpak
# bundle) get a hidden remote with a blank URL — `flatpak remotes` does not even
# list it, so fall back to the ostree config before giving up.
flatpak_remote_url() {
    local name="$1" url=""
    url="$(flatpak remotes --system --columns=name,url 2>/dev/null \
           | awk -v o="$name" -F'\t' '$1==o {print $2; exit}')"
    if [[ -z "$url" ]] && [[ -r /var/lib/flatpak/repo/config ]]; then
        url="$(awk -v o="$name" '
            $0 == "[remote \"" o "\"]" { inside = 1; next }
            /^\[/ { inside = 0 }
            inside && /^url=/ { sub(/^url=/, ""); print; exit }
        ' /var/lib/flatpak/repo/config)"
    fi
    printf '%s' "$url"
}

# Does polkit let an active session update signed system flatpaks without a
# password? If yes, moving them to a per-user install buys nothing.
flatpak_active_allowed() {
    command -v pkaction >/dev/null 2>&1 || return 1
    pkaction --action-id org.freedesktop.Flatpak.app-update --verbose 2>/dev/null \
        | grep -q 'implicit active:[[:space:]]*yes'
}

cmd_flatpaks() {
    has_flatpak || die "flatpak is not installed"

    local -a sys_apps=() user_apps=()
    mapfile -t sys_apps  < <(flatpak_apps --system)
    mapfile -t user_apps < <(flatpak_apps --user)

    printf '%sflatpak%s — %s%d%s system-wide, %s%d%s per-user\n\n' \
        "${C_BOLD}" "${C_RESET}" \
        "${C_BOLD}" "${#sys_apps[@]}" "${C_RESET}" \
        "${C_BOLD}" "${#user_apps[@]}" "${C_RESET}"

    if [[ "${#sys_apps[@]}" -gt 0 ]]; then
        printf '%ssystem%s  %s(/var/lib/flatpak)%s\n' \
            "${C_CYAN}" "${C_RESET}" "${C_DIM}" "${C_RESET}"
        flatpak list --system --app --columns=application,size 2>/dev/null \
            | sed 's/^/  /'
    fi
    if [[ "${#user_apps[@]}" -gt 0 ]]; then
        printf '\n%suser%s  %s(~/.local/share/flatpak)%s\n' \
            "${C_CYAN}" "${C_RESET}" "${C_DIM}" "${C_RESET}"
        flatpak list --user --app --columns=application,size 2>/dev/null \
            | sed 's/^/  /'
    fi

    # --- recommendation ------------------------------------------------------
    [[ "${#sys_apps[@]}" -gt 0 ]] || return 0
    printf '\n'
    if flatpak_active_allowed; then
        info "polkit allows an active session to update system flatpaks without a password"
        printf '  %sMoving them to a per-user install is not necessary — it would re-download\n' "${C_DIM}"
        printf '  every app and runtime. Only worth it if updates must run with no active\n'
        printf '  session at all (a real cron job / timer without a login).%s\n' "${C_RESET}"
    else
        warn "system flatpaks need authorization to update on this machine"
        printf '  %sPer-user installs never need a password:%s %smao flatpak-to-user%s\n' \
            "${C_DIM}" "${C_RESET}" "${C_BOLD}" "${C_RESET}"
    fi
}

cmd_flatpak_to_user() {
    has_flatpak || die "flatpak is not installed"

    local dry=0 assume_yes=0
    local arg
    for arg in "$@"; do
        case "$arg" in
            --dry-run) dry=1 ;;
            -y|--yes)  assume_yes=1 ;;
            *)         die "flatpak-to-user: unknown option: $arg" ;;
        esac
    done

    local -a apps=()
    mapfile -t apps < <(flatpak_apps --system)
    if [[ "${#apps[@]}" -eq 0 ]]; then
        info "no system-wide flatpak apps — nothing to migrate"
        return 0
    fi

    # --- split into migratable and not ---------------------------------------
    # An app whose origin has no URL came from a local .flatpak bundle; there is
    # no remote to reinstall it from, so it must stay where it is.
    local app origin url
    local -a movable=() stuck=()
    for app in "${apps[@]}"; do
        origin="$(flatpak_origin "$app")"
        url="$(flatpak_remote_url "${origin:-}")"
        if [[ -n "$origin" ]] && [[ -n "$url" ]]; then
            movable+=("$app")
        else
            stuck+=("$app")
        fi
    done

    # --- preview -------------------------------------------------------------
    printf '%sPlan%s — move %d of %d app(s) to your user install:\n\n' \
        "${C_BOLD}" "${C_RESET}" "${#movable[@]}" "${#apps[@]}"
    for app in "${movable[@]}"; do
        origin="$(flatpak_origin "$app")"
        printf '  %s%s%s  %s(from %s)%s\n' \
            "${C_GREEN}" "$app" "${C_RESET}" "${C_DIM}" "${origin}" "${C_RESET}"
    done
    if [[ "${#stuck[@]}" -gt 0 ]]; then
        printf '\n  %sstaying system-wide — installed from a local bundle, no remote to\n' "${C_YELLOW}"
        printf '  reinstall from:%s\n' "${C_RESET}"
        for app in "${stuck[@]}"; do
            printf '    %s%s%s\n' "${C_DIM}" "$app" "${C_RESET}"
        done
    fi
    if [[ "${#movable[@]}" -eq 0 ]]; then
        printf '\n'
        info "nothing can be migrated"
        return 0
    fi
    printf '\n  %sEach app is installed for your user first, and only removed from the\n' "${C_DIM}"
    printf '  system install once that succeeded. Runtimes follow as dependencies, so\n'
    printf '  expect a sizeable download. App data in ~/.var/app is shared and stays\n'
    printf '  untouched. Removing system apps may ask for your password.%s\n\n' "${C_RESET}"

    if flatpak_active_allowed; then
        warn "note: your system flatpaks already update without a password (polkit allow_active)"
    fi

    if [[ "$dry" -eq 1 ]]; then
        info "dry run — nothing was changed"
        return 0
    fi

    if [[ "$assume_yes" -ne 1 ]]; then
        if [[ ! -t 0 ]]; then
            die "flatpak-to-user needs a terminal to confirm (or pass -y)"
        fi
        local answer=""
        printf '%smaomao:%s Proceed? [y/N] ' "${C_CYAN}" "${C_RESET}" >&2
        IFS= read -r answer 2>/dev/null || answer=""
        case "${answer,,}" in
            y|yes) ;;
            *) info "aborted"; return 0 ;;
        esac
    fi

    # --- make sure the origins exist as user remotes --------------------------
    for app in "${movable[@]}"; do
        origin="$(flatpak_origin "$app")"
        if ! flatpak remotes --user --columns=name 2>/dev/null | grep -qx "$origin"; then
            url="$(flatpak_remote_url "$origin")"
            info "adding user remote: $origin"
            flatpak remote-add --user --if-not-exists "$origin" "$url" \
                || warn "could not add remote $origin"
        fi
    done

    # --- migrate app by app ---------------------------------------------------
    local -a moved=() failed=()
    for app in "${movable[@]}"; do
        origin="$(flatpak_origin "$app")"
        info "installing for user: $app"
        if ! flatpak install --user -y "$origin" "$app"; then
            warn "user install failed: $app — leaving the system copy in place"
            failed+=("$app")
            continue
        fi
        info "removing system copy: $app"
        if flatpak uninstall --system -y "$app"; then
            moved+=("$app")
        else
            warn "could not remove the system copy of $app — it is now installed twice"
            failed+=("$app")
        fi
    done

    if [[ "${#moved[@]}" -gt 0 ]]; then
        info "reclaiming unused system runtimes → flatpak uninstall --system --unused"
        flatpak uninstall --system --unused -y || warn "could not remove unused runtimes"
    fi

    printf '\n'
    info "migrated: ${#moved[@]} — failed/skipped: ${#failed[@]}"
    [[ "${#failed[@]}" -eq 0 ]] || printf '  %s%s%s\n' "${C_YELLOW}" "${failed[*]}" "${C_RESET}"
}

cmd_outdated() {
    info "checking for available updates → paru -Qu"
    paru -Qu "$@"

    local extra
    if has_flatpak; then
        extra="$(flatpak_outdated)"
        if [[ -n "$extra" ]]; then
            info "flatpak updates:"
            printf '%s\n' "$extra"
        fi
    fi
    if has_snap; then
        extra="$(snap_outdated)"
        if [[ -n "$extra" ]]; then
            info "snap updates:"
            printf '%s\n' "$extra"
        fi
    fi
}

cmd_system() {
    local sub="${1:-}"
    shift 2>/dev/null || true
    case "$sub" in
        update)    cmd_system_update "$@" ;;
        uninstall) cmd_system_uninstall "$@" ;;
        *)
            printf '%smao system%s — manage the mao installation itself\n\n' "${C_BOLD}" "${C_RESET}"
            printf '  %smao system update%s      update mao to the latest version\n' "${C_GREEN}" "${C_RESET}"
            printf '  %smao system uninstall%s   remove mao, mao-tray & completions\n' "${C_GREEN}" "${C_RESET}"
            ;;
    esac
}

cmd_system_update() {
    if ! command -v curl >/dev/null 2>&1; then
        die "curl is required. Install it with: sudo pacman -S curl"
    fi

    local tmp
    tmp="$(mktemp /tmp/mao-update.XXXXXX)"
    trap 'rm -f "$tmp"' EXIT

    # --- update mao ---------------------------------------------------------
    local current_path
    current_path="$(command -v mao 2>/dev/null)" || die "cannot locate the mao binary"
    info "downloading latest mao…"
    if ! curl -fsSL -H "Accept: application/vnd.github.raw" "${MAO_REPO_API}/mao?ref=main" -o "$tmp"; then
        die "failed to download latest mao"
    fi
    chmod +x "$tmp"
    mv "$tmp" "$current_path"
    info "mao updated → $current_path"

    # --- update mao-tray (only if installed) --------------------------------
    local tray_path
    tray_path="$(command -v mao-tray 2>/dev/null)" || true
    if [[ -n "$tray_path" ]]; then
        info "downloading latest mao-tray…"
        tmp="$(mktemp /tmp/mao-tray-update.XXXXXX)"
        if curl -fsSL -H "Accept: application/vnd.github.raw" "${MAO_REPO_API}/mao-tray?ref=main" -o "$tmp"; then
            chmod +x "$tmp"
            mv "$tmp" "$tray_path"
            info "mao-tray updated → $tray_path"
        else
            warn "failed to download latest mao-tray — skipping"
        fi
    fi

    printf '\n'
    "$current_path" version
}

cmd_system_uninstall() {
    if ! command -v curl >/dev/null 2>&1; then
        die "curl is required for uninstall. Run manually:\n  curl -sSL ${MAO_HOMEPAGE}uninstall.sh | sh"
    fi
    local tmp
    tmp="$(mktemp /tmp/mao-uninstall.XXXXXX.sh)"
    trap 'rm -f "$tmp"' EXIT
    info "downloading uninstall script…"
    if ! curl -fsSL -H "Accept: application/vnd.github.raw" "${MAO_REPO_API}/uninstall.sh?ref=main" -o "$tmp"; then
        die "failed to download uninstall.sh from ${MAO_REPO_API}"
    fi
    chmod +x "$tmp"
    exec sh "$tmp" "$@"
}

cmd_autoremove() {
    local show_info=1
    local passthrough=()
    for a in "$@"; do
        case "$a" in
            --no-info) show_info=0 ;;
            *)         passthrough+=("$a") ;;
        esac
    done

    local orphans
    orphans="$(paru -Qtdq 2>/dev/null || true)"
    if [[ -z "$orphans" ]]; then
        info "No orphaned packages. Nothing to do."
        exit 0
    fi

    if [[ $show_info -eq 1 ]]; then
        printf '%smaomao:%s the following orphaned packages will be removed:\n' \
            "${C_CYAN}" "${C_RESET}" >&2
        while IFS= read -r pkg; do
            printf '  %s- %s%s\n' "${C_DIM}" "$pkg" "${C_RESET}" >&2
        done <<<"$orphans"
        printf '%s(pass --no-info to skip this preview)%s\n' \
            "${C_DIM}" "${C_RESET}" >&2
    fi

    # shellcheck disable=SC2086
    exec paru -Rns $orphans "${passthrough[@]}"
}

# ---------------------------------------------------------------------------
# Main dispatch
# ---------------------------------------------------------------------------
main() {
    if [[ $# -eq 0 ]]; then
        print_help
        exit 0
    fi

    local cmd="$1"
    shift

    case "$cmd" in
        help|--help|-h)        print_help ;;
        version|--version|-v)  print_version ;;
        system)                cmd_system "$@" ;;

        # Explicit passthrough separator: `mao -- <anything>` → paru <anything>
        --)                    require_paru
                               info "passthrough → paru $*"
                               exec paru "$@" ;;

        update)        require_paru; cmd_update "$@" ;;
        update-db)     require_paru
                       info "refreshing package databases → paru -Syy"
                       exec paru -Syy "$@" ;;
        install)       require_paru
                       [[ $# -gt 0 ]] || die "install: at least one package name required"
                       sudo -v || die "sudo authentication failed"
                       info "installing: $* → paru -S $*"
                       exec paru -S "$@" ;;
        remove)        require_paru
                       [[ $# -gt 0 ]] || die "remove: at least one package name required"
                       info "removing: $* → paru -Rns $*"
                       exec paru -Rns "$@" ;;
        search)        require_paru
                       [[ $# -gt 0 ]] || die "search: a query is required"
                       info "searching for: $* → paru -Ss $*"
                       exec paru -Ss "$@" ;;
        info)          require_paru
                       [[ $# -gt 0 ]] || die "info: package name required"
                       info "package info: $* → paru -Si $*"
                       exec paru -Si "$@" ;;
        list)          require_paru
                       info "explicitly installed packages → paru -Qe"
                       exec paru -Qe "$@" ;;
        list-all)      require_paru
                       info "all installed packages → paru -Q"
                       exec paru -Q "$@" ;;
        owns)          require_paru
                       [[ $# -gt 0 ]] || die "owns: file path required"
                       info "owner of $* → paru -Qo $*"
                       exec paru -Qo "$@" ;;
        files)         require_paru
                       [[ $# -gt 0 ]] || die "files: package name required"
                       info "files in $* → paru -Ql $*"
                       exec paru -Ql "$@" ;;
        orphans)       require_paru
                       info "listing orphaned packages → paru -Qtdq"
                       exec paru -Qtdq "$@" ;;
        clean)         require_paru
                       info "cleaning package cache → paru -Sc"
                       exec paru -Sc "$@" ;;
        clean-all)     require_paru
                       info "emptying package cache → paru -Scc"
                       exec paru -Scc "$@" ;;
        autoremove)    require_paru; cmd_autoremove "$@" ;;
        outdated)      require_paru; cmd_outdated "$@" ;;

        # Flatpak helpers — these never touch paru, so no require_paru here.
        # The --flag spellings are intercepted too; without them they would be
        # forwarded to paru as unknown arguments.
        flatpaks|flatpak-status|--flatpaks)
                       cmd_flatpaks "$@" ;;
        flatpak-to-user|--flatpak-to-user)
                       cmd_flatpak_to_user "$@" ;;

        *)             # Everything else is passthrough.
                       require_paru
                       info "passthrough → paru $cmd${*:+ $*}"
                       exec paru "$cmd" "$@" ;;
    esac
}

main "$@"
