<?php
declare(strict_types=1);

namespace MeshClient;

/**
 * Nainstalovaná verze klienta a nejnovější vydání na GitHubu (pro nenápadné upozornění v rozhraní).
 *
 * Nainstalovaná verze: soubor .version (zapisuje bin/update.sh i meshcore-stack), jinak git tag
 * u instalace z gitu. Nejnovější vydání se zjišťuje z tagů na GitHubu nejvýš jednou za 12 hodin
 * (výsledek v worker_state), po chybě nejdřív za hodinu.
 */
final class Version
{
    public const REPO = 'pmalecek/meshcore-klient';
    private const TTL = 43200;
    private const TTL_ERROR = 3600;

    public static function installed(string $root): ?string
    {
        $f = $root . '/.version';
        if (is_file($f)) {
            $v = trim((string) file_get_contents($f));
            if (self::valid($v)) {
                return $v;
            }
        }
        if (is_dir($root . '/.git') && function_exists('shell_exec')) {
            $v = trim((string) @shell_exec('git -C ' . escapeshellarg($root) . ' describe --tags --abbrev=0 2>/dev/null'));
            if (self::valid($v)) {
                return $v;
            }
        }
        return null;
    }

    /** @return array{installed:?string, latest:?string, available:bool, docker:bool} */
    public static function info(Db $db, string $root): array
    {
        $cur = self::installed($root);
        $latest = self::latest($db);
        return [
            'installed' => $cur,
            'latest'    => $latest,
            'available' => $cur !== null && $latest !== null && version_compare(ltrim($latest, 'v'), ltrim($cur, 'v'), '>'),
            'docker'    => is_file('/.dockerenv'),
        ];
    }

    public static function latest(Db $db): ?string
    {
        $row = $db->one("SELECT v FROM worker_state WHERE k = 'latest_release'");
        $c = $row ? json_decode((string) $row['v'], true) : null;
        if (is_array($c) && (int) ($c['checked'] ?? 0) > time() - (($c['tag'] ?? null) ? self::TTL : self::TTL_ERROR)) {
            return $c['tag'] ?? null;
        }
        $tag = self::fetch();
        if ($tag === null && is_array($c) && !empty($c['tag'])) {
            $tag = (string) $c['tag']; // GitHub nedostupný – ponechat poslední známou verzi
        }
        $db->query("INSERT INTO worker_state (k, v) VALUES ('latest_release', ?) ON DUPLICATE KEY UPDATE v = VALUES(v), updated_at = CURRENT_TIMESTAMP(6)",
            [json_encode(['tag' => $tag, 'checked' => time()])]);
        return $tag;
    }

    private static function fetch(): ?string
    {
        if (!function_exists('curl_init')) {
            return null;
        }
        $ch = curl_init('https://api.github.com/repos/' . self::REPO . '/tags?per_page=100');
        curl_setopt_array($ch, [
            CURLOPT_RETURNTRANSFER => true,
            CURLOPT_CONNECTTIMEOUT => 4,
            CURLOPT_TIMEOUT        => 6,
            CURLOPT_HTTPHEADER     => ['Accept: application/vnd.github+json', 'User-Agent: meshcore-klient'],
        ]);
        $body = curl_exec($ch);
        $code = (int) curl_getinfo($ch, CURLINFO_HTTP_CODE);
        curl_close($ch);
        $list = $code === 200 && is_string($body) ? json_decode($body, true) : null;
        if (!is_array($list)) {
            return null;
        }
        $best = null;
        foreach ($list as $t) {
            $n = is_array($t) ? (string) ($t['name'] ?? '') : '';
            if (self::valid($n) && ($best === null || version_compare(ltrim($n, 'v'), ltrim($best, 'v'), '>'))) {
                $best = $n;
            }
        }
        return $best;
    }

    private static function valid(string $v): bool
    {
        return (bool) preg_match('/^v?\d+(\.\d+){1,3}$/', $v);
    }
}
