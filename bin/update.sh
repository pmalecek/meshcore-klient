#!/usr/bin/env bash
# MeshCore klient – aktualizace instalace bez Dockeru podle vydání (tagů) na GitHubu.
#
#   sudo bin/update.sh              # zjistí nejnovější verzi, ukáže změny, po potvrzení aktualizuje
#   sudo bin/update.sh --check      # jen ukáže, jestli je k dispozici nová verze
#
# Postup: záloha souborů a databáze (data/backups) → stažení vydání → přepsání souborů
# (config/config.local.php a data/ zůstanou) → práva podle původního vlastníka → migrace DB
# → restart služby meshcore-worker (systemd). Instalace z gitu se aktualizuje přes git (fast-forward na tag).
#
# Volby:
#   --check            jen zkontrolovat, nic neměnit
#   -y, --yes          bez potvrzování
#   --version=vX.Y.Z   konkrétní verze místo nejnovější (i starší – návrat zpět)
#   --force            aktualizovat i na stejnou verzi (přepsat soubory)
#   --prune            smazat soubory, které ve vydání už nejsou (kromě konfigurace a data/)
#   --no-backup        bez zálohy souborů a databáze
#   --no-restart       nerestartovat worker
#   -h, --help         nápověda
#
# Proměnné prostředí: MESHCORE_REPO (výchozí pmalecek/meshcore-klient), MESHCORE_KEEP_BACKUPS (výchozí 5).
set -euo pipefail

# Vše ve funkcích: skript během aktualizace přepíše sám sebe a bash ho načítá postupně.
REPO="${MESHCORE_REPO:-pmalecek/meshcore-klient}"
KEEP_BACKUPS="${MESHCORE_KEEP_BACKUPS:-5}"
DIR=""; OWNER=""; TMP=""
CHECK=0; YES=0; FORCE=0; PRUNE=0; BACKUP=1; RESTART=1; WANT=""

say()  { printf '==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '⚠ %s\n' "$*" >&2; }
die()  { printf '✘ %s\n' "$*" >&2; exit 1; }
cleanup() { [ -n "$TMP" ] && rm -rf "$TMP"; return 0; }

usage() { sed -n '2,/^set -euo/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; }

confirm() {
    [ "$YES" = 1 ] && return 0
    local a=""
    if { : < /dev/tty; } 2>/dev/null; then
        read -r -p "$1 [a/N] " a < /dev/tty || true
    else
        die "Bez terminálu nelze potvrdit – spusť s --yes."
    fi
    case "$a" in a|A|ano|y|Y|yes) return 0 ;; *) return 1 ;; esac
}

# vlastník souboru (user:group) – Linux i macOS
owner_of() { stat -c '%U:%G' "$1" 2>/dev/null || stat -f '%Su:%Sg' "$1"; }

# volání PHP s kódem ze stdin (JSON z GitHubu, porovnání verzí, konfigurace)
phpx() { php -d display_errors=stderr -r "$1" -- "${@:2}"; }

gh_api() {
    curl -fsSL -H 'Accept: application/vnd.github+json' -H 'User-Agent: meshcore-klient-update' \
        "https://api.github.com/repos/$REPO/$1"
}

# seznam tagů (git ls-remote nemá limit API; bez gitu GitHub API)
tag_names() {
    if command -v git >/dev/null; then
        git ls-remote --tags --refs "https://github.com/$REPO.git" 2>/dev/null | sed 's#.*refs/tags/##' && return 0
    fi
    gh_api 'tags?per_page=100' | phpx 'foreach (json_decode(stream_get_contents(STDIN), true) ?: [] as $t) { echo $t["name"], "\n"; }'
}

latest_tag() {
    tag_names | phpx '
        $t = preg_split("/\s+/", trim(stream_get_contents(STDIN))) ?: [];
        $t = array_values(array_filter($t, fn($n) => preg_match("/^v?\d+(\.\d+)*$/", $n)));
        usort($t, fn($a, $b) => version_compare(ltrim($b, "v"), ltrim($a, "v")));
        echo $t[0] ?? "";'
}

# porovnání verzí: vrací -1 / 0 / 1
vcmp() { phpx 'echo version_compare(ltrim($argv[1], "v"), ltrim($argv[2], "v"));' "$1" "$2"; }

show_changes() {
    local from="$1" to="$2"
    [ -n "$from" ] || return 0
    local list
    list="$(gh_api "compare/$from...$to" 2>/dev/null | phpx '
        $j = json_decode(stream_get_contents(STDIN), true) ?: [];
        foreach ($j["commits"] ?? [] as $c) {
            $m = strtok((string) ($c["commit"]["message"] ?? ""), "\n");
            if ($m !== "" && $m !== false) { echo "  • ", $m, "\n"; }
        }' 2>/dev/null || true)"
    if [ -n "$list" ]; then
        say "Změny $from → $to:"
        printf '%s\n' "$list"
    fi
}

# přístup k DB z config/config.local.php (+ proměnné MC_*) – řádky: host, port, socket, db, user, pass
db_params() {
    (cd "$DIR" && phpx '
        $c = require "config/config.php";
        $d = $c["database"] ?? [];
        $dsn = (string) ($d["dsn"] ?? "");
        $p = [];
        foreach (explode(";", preg_replace("/^mysql:/", "", $dsn)) as $kv) {
            [$k, $v] = array_pad(explode("=", $kv, 2), 2, "");
            $p[trim($k)] = trim($v);
        }
        echo implode("\n", [$p["host"] ?? "localhost", $p["port"] ?? "", $p["unix_socket"] ?? "",
            $p["dbname"] ?? "", (string) ($d["user"] ?? ""), (string) ($d["password"] ?? $d["pass"] ?? "")]), "\n";')
}

backup() {
    local ver="$1" stamp dest
    stamp="$(date +%Y%m%d-%H%M%S)"
    dest="$DIR/data/backups"
    mkdir -p "$dest"
    chmod 700 "$dest" 2>/dev/null || true

    say "Záloha souborů → data/backups/klient-$ver-$stamp.tar.gz"
    tar -czf "$dest/klient-$ver-$stamp.tar.gz" -C "$DIR" --exclude=./data --exclude=./.git . \
        || die "Záloha souborů selhala."

    local dump=""
    command -v mariadb-dump >/dev/null && dump=mariadb-dump
    [ -z "$dump" ] && command -v mysqldump >/dev/null && dump=mysqldump
    if [ -z "$dump" ]; then
        warn "Chybí mariadb-dump / mysqldump – databáze se nezálohuje."
    else
        local host port sock db user pass
        { read -r host; read -r port; read -r sock; read -r db; read -r user; read -r pass; } < <(db_params)
        if [ -z "$db" ]; then
            warn "V konfiguraci chybí název databáze – databáze se nezálohuje."
        else
            local args=(--single-transaction --quick --routines -u "$user")
            if [ -n "$sock" ]; then args+=(--socket="$sock"); else args+=(-h "$host"); fi
            [ -n "$port" ] && args+=(-P "$port")
            say "Záloha databáze $db → data/backups/db-$ver-$stamp.sql.gz"
            if ! MYSQL_PWD="$pass" "$dump" "${args[@]}" "$db" 2>"$TMP/dump.err" | gzip > "$dest/db-$ver-$stamp.sql.gz"; then
                cat "$TMP/dump.err" >&2
                rm -f "$dest/db-$ver-$stamp.sql.gz"
                confirm "Záloha databáze selhala. Pokračovat bez ní?" || die "Přerušeno."
            fi
        fi
    fi
    chmod 600 "$dest"/*-"$stamp".* 2>/dev/null || true

    # starší zálohy pryč (ponechá posledních N od každého druhu)
    local kind
    for kind in klient db; do
        # shellcheck disable=SC2012
        ls -1t "$dest"/"$kind"-*.gz 2>/dev/null | tail -n +"$((KEEP_BACKUPS + 1))" | while IFS= read -r f; do rm -f "$f"; done
    done
}

update_files() {
    local tag="$1"
    if [ -d "$DIR/.git" ]; then
        say "Instalace z gitu – stahuji tagy"
        git -C "$DIR" diff --quiet && git -C "$DIR" diff --cached --quiet \
            || die "V gitu jsou neuložené změny (git status) – nejdřív je ulož nebo zahoď."
        git -C "$DIR" fetch --tags --quiet origin
        if git -C "$DIR" symbolic-ref -q HEAD >/dev/null; then
            git -C "$DIR" merge --ff-only --quiet "$tag" \
                || die "Nejde o posun vpřed (fast-forward) na $tag – vyřeš ručně v gitu."
        else
            git -C "$DIR" -c advice.detachedHead=false checkout --quiet "$tag"
        fi
        return
    fi

    say "Stahuji $tag"
    curl -fsSL "https://github.com/$REPO/archive/refs/tags/$tag.tar.gz" -o "$TMP/klient.tar.gz" \
        || die "Stažení selhalo."
    mkdir -p "$TMP/x"
    tar -xzf "$TMP/klient.tar.gz" -C "$TMP/x" --strip-components=1
    [ -f "$TMP/x/bin/migrate.php" ] && [ -d "$TMP/x/public" ] || die "Stažený archiv nevypadá jako meshcore-klient."

    say "Přepisuji soubory v $DIR"
    if command -v rsync >/dev/null; then
        local args=(-rlt --exclude=/config/config.local.php --exclude=/data/ --exclude=/.version --exclude=/.git/)
        [ "$PRUNE" = 1 ] && args+=(--delete)
        rsync "${args[@]}" "$TMP/x/" "$DIR/"
    else
        [ "$PRUNE" = 1 ] && warn "--prune potřebuje rsync – staré soubory zůstanou."
        rm -f "$TMP/x/config/config.local.php"
        rm -rf "$TMP/x/data"
        (cd "$TMP/x" && tar -cf - .) | (cd "$DIR" && tar -xf - --no-same-owner)
    fi
}

fix_owner() {
    [ "$(id -u)" = 0 ] || return 0
    [ -n "$OWNER" ] && [ "$OWNER" != "root:root" ] && [ "$OWNER" != "root:wheel" ] || return 0
    say "Vlastník souborů: $OWNER"
    chown -R "$OWNER" "$DIR"
    chmod 640 "$DIR/config/config.local.php" 2>/dev/null || true
}

as_owner() {
    local u="${OWNER%%:*}"
    if [ "$(id -u)" = 0 ] && [ -n "$u" ] && [ "$u" != root ] && command -v sudo >/dev/null; then
        sudo -u "$u" "$@"
    else
        "$@"
    fi
}

restart_worker() {
    if command -v systemctl >/dev/null && grep -q meshcore-worker <<<"$(systemctl list-unit-files meshcore-worker.service 2>/dev/null)"; then
        if [ "$(id -u)" = 0 ]; then
            say "Restartuji meshcore-worker"
            systemctl restart meshcore-worker
            systemctl is-active --quiet meshcore-worker && info "běží" || warn "meshcore-worker neběží – journalctl -u meshcore-worker -e"
        elif command -v sudo >/dev/null; then
            say "Restartuji meshcore-worker (sudo)"
            sudo systemctl restart meshcore-worker || warn "Restart selhal – spusť: sudo systemctl restart meshcore-worker"
        else
            warn "Restartuj worker: systemctl restart meshcore-worker"
        fi
    elif pgrep -f 'bin/worker\.php' >/dev/null 2>&1; then
        warn "Worker běží mimo systemd – restartuj ho ručně, jinak poběží se starým kódem."
    else
        info "Služba meshcore-worker nenalezena (běží-li worker jinak, restartuj ho ručně)."
    fi
}

main() {
    while [ $# -gt 0 ]; do
        case "$1" in
            --check) CHECK=1 ;;
            -y|--yes) YES=1 ;;
            --force) FORCE=1 ;;
            --prune) PRUNE=1 ;;
            --no-backup) BACKUP=0 ;;
            --no-restart) RESTART=0 ;;
            --version=*) WANT="${1#*=}" ;;
            --version) shift; WANT="${1:-}" ;;
            -h|--help) usage; exit 0 ;;
            *) die "Neznámá volba: $1 (viz --help)" ;;
        esac
        shift
    done

    DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    [ -f "$DIR/bin/migrate.php" ] && [ -f "$DIR/config/config.php" ] || die "Skript neleží v instalaci meshcore-klienta ($DIR)."
    command -v curl >/dev/null || die "Chybí curl."
    command -v tar  >/dev/null || die "Chybí tar."
    command -v php  >/dev/null || die "Chybí php."
    OWNER="$(owner_of "$DIR/public/index.php")"

    local cur=""
    if [ -d "$DIR/.git" ]; then
        cur="$(git -C "$DIR" describe --tags --exact-match 2>/dev/null || git -C "$DIR" describe --tags --abbrev=0 2>/dev/null || true)"
    fi
    [ -z "$cur" ] && [ -f "$DIR/.version" ] && cur="$(tr -d ' \n\r' < "$DIR/.version")"

    local tag="$WANT"
    if [ -z "$tag" ]; then
        tag="$(latest_tag)" || true
        [ -n "$tag" ] || die "Nepodařilo se zjistit nejnovější verzi z GitHubu ($REPO)."
    fi

    say "Instalace:  $DIR"
    info "nainstalováno: ${cur:-neznámá verze}"
    info "na GitHubu:    $tag"

    if [ -n "$cur" ] && [ "$FORCE" = 0 ]; then
        local c; c="$(vcmp "$cur" "$tag")"
        if [ "$c" = 0 ]; then
            say "Klient je aktuální."
            exit 0
        fi
        [ "$c" = 1 ] && [ -z "$WANT" ] && { say "Nainstalovaná verze je novější než poslední vydání."; exit 0; }
        [ "$c" = 1 ] && warn "Návrat na starší verzi – migrace databáze se nevracejí."
    fi
    if [ "$CHECK" = 1 ]; then
        [ -n "$cur" ] && [ "$(vcmp "$cur" "$tag")" = -1 ] && show_changes "$cur" "$tag"
        say "K dispozici: $tag (aktualizace: $0)"
        exit 0
    fi

    [ -n "$cur" ] && [ "$(vcmp "$cur" "$tag")" = -1 ] && show_changes "$cur" "$tag"

    if [ ! -w "$DIR" ] || [ ! -w "$DIR/public" ]; then
        die "Do $DIR nelze zapisovat – spusť přes sudo."
    fi
    confirm "Aktualizovat na $tag?" || die "Přerušeno."

    TMP="$(mktemp -d)"
    trap cleanup EXIT

    [ "$BACKUP" = 1 ] && backup "${cur:-neznama}"
    update_files "$tag"
    fix_owner

    say "Migrace databáze"
    (cd "$DIR" && as_owner php bin/migrate.php) || die "Migrace selhala – zálohy jsou v $DIR/data/backups."

    if [ ! -d "$DIR/.git" ]; then
        printf '%s\n' "$tag" > "$DIR/.version"
        [ "$(id -u)" = 0 ] && [ -n "$OWNER" ] && chown "$OWNER" "$DIR/.version" 2>/dev/null || true
    fi
    [ "$RESTART" = 1 ] && restart_worker

    say "Hotovo: meshcore-klient $tag"
    info "V prohlížeči stačí obnovit stránku (případně vymazat mezipaměť PWA)."
}

main "$@"
exit
