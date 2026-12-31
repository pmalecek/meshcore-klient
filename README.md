# MeshCore klient

Webový klient pro [MeshCore](https://meshcore.co.uk/), který má tři režimy:

- **Home Assistant:** běží nad integrací [meshcore-ha](https://github.com/meshcore-dev/meshcore-ha).
  Companion je připojený k Home Assistantu a klient k němu přistupuje z prohlížeče odkudkoli.
- **meshcore-server:** místo Home Assistantu běží nad [meshcore-server](https://github.com/pmalecek/meshcore-server),
  samostatným serverem, který drží spojení s companionem (WiFi, USB, BLE). Viz [Napojení na meshcore-server](#napojení-na-meshcore-server).
- **Bluetooth (`/ble`):** připojí companion přímo z prohlížeče přes Web Bluetooth (Chrome / Edge).
  Funguje i bez přihlášení a lze ho nainstalovat jako aplikaci (PWA).

Používá PHP 8.3, MariaDB / MySQL, jQuery a Bootstrap 5. Všechny knihovny jsou přibalené lokálně, nic se nenačítá z CDN.
Rozhraní je v češtině.

Pokud se ti klient hodí, můžeš mě podpořit:

<a href="https://buymeacoffee.com/pmalecek89" target="_blank"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" height="40"></a>

## Co umí

- **Zprávy a kanály:**
  - DM, kanály a room servery.
  - Nepřečtené zprávy, oblíbené, vyhledávání, zmínky `@[jméno]`, vizitky kontaktů.
  - Skrývání duplicitních zpráv.
  - Rychlé reakce (👍 ❤️ 😂 …) ve formátu aplikace MeshCore One: zobrazí se jako čipy pod zprávou a odesílat je jde
    v DM i v kanálech ve všech režimech (Home Assistant, meshcore-server i Bluetooth).
- **Doručení DM:** 3 pokusy známou cestou, pak reset cesty a 3 pokusy floodem. Potvrzení přes ACK.
  „Odeslat znovu“ pošle u DM tutéž zprávu se stejným časem a dalším číslem pokusu (nové kolo 3 + 3),
  takže příjemce ji pozná jako opakování a pošle ACK – dodatečné vyžádání potvrzení. Platí pro zprávy
  odeslané od v1.0.20; v režimu meshcore-server je potřeba server 0.17+ (se starším vznikne nová zpráva).
  V detailu příchozí DM, která přišla floodem, jde zvolenou cestu použít pro odesílání („Použít pro odesílání“ –
  cesta se obrátí směrem k odesílateli). Platí jednorázově: když na ní zprávy neprojdou, po 3 pokusech se
  zapomene a companion se naučí jinou (meshcore-server 0.18+). V režimu HA cesty příchozích DM dohledává worker
  ze zachycených paketů (HA je přidává jen ke zprávám v kanálech), další kopie téhož paketu jsou další cesty.
- **Limit provozu v meshcore-ha:**
  - Zprávy do kanálů čekají ve frontě a odešlou se samy.
  - Ukazatel zbývajícího kreditu.
  - Při malém kreditu se zkrátí opakování DM.
- **Heard:**
  - Přes [CoreScope analyzer](https://analyzer.meshcore.cz) klient zjistí, kolik observerů zachytilo odeslanou zprávu v kanálu.
  - Zobrazí region (scope) zprávy.
- **Trasy:**
  - Zachycené cesty paketu s dohledáním repeaterů a minimapa trasy.
  - Mapa sítě.
  - Tlačítko **Odpovědět trasou**: pošle `@[jméno]: Rep1←Rep2←…`.
- **Kontakty:**
  - Přidání z vizitky, klíče nebo slyšených uzlů, úklid starých kontaktů.
  - Stav repeaterů a vzdálená správa (přihlášení jako host / admin, příkazy).
- **Zařízení:**
  - MQTT brokery, companion a sledované uzly z HA s grafy senzorů.
  - Verze firmwaru companionu.
- **Kanály:** přidání (hashtagový, Public, soukromý s klíčem i nový), odebrání a sdílení klíče.
  U každého kanálu jde nastavit region (flood scope), do kterého se zprávy odesílají.
- **Číslování DM** (volitelně v nastavení konverzace): odesílané zprávy dostanou předponu „[1]“, „[2]“…
  Když čísluje i protistrana, chat upozorní na její zprávy, které nedorazily (mezera v řadě).
- **Region u kontaktu** (DM, room server, repeater): použije se, když companion posílá kontaktu floodem
  (cesta není známá, po resetu cesty, poslední pokusy o doručení) a u přihlášení a správy uzlu.
  Zprávy se známou cestou region nepoužívají.
- **Vzhled:**
  - Světlý, tmavý, podle systému nebo podle slunce.
  - Pozadí chatů (barva, vzor, vlastní obrázek).
- **Přihlášení:** jménem a kódem TOTP (Google Authenticator, Aegis, 2FAS…), volitelně i heslem.
- **Uchování zpráv:** nastavitelné globálně i pro jednotlivé konverzace.

## Jak to funguje

```
MeshCore companion ──BLE/USB── Home Assistant (meshcore-ha)
                                    │  WebSocket (události)     ▲ REST / WS (odeslání)
                                    ▼                           │
                             bin/worker.php ──► MariaDB ◄── public/ (web)

MeshCore companion ──Web Bluetooth── prohlížeč (/ble) ──(volitelně)──► server (synchronizace, heard)
```

- **Worker** (`bin/worker.php`) drží trvalé WebSocket spojení s HA.
  - Ukládá zprávy, potvrzení doručení a stav zařízení do DB.
  - Obsluhuje frontu odesílání a opakování DM.
  - Po výpadku HA nebo DB se sám znovu připojí.
- **Web** (`public/`) čte z DB a nové zprávy dostává přes long-polling. Token k HA zůstává jen na serveru.
- **Timer** (`bin/heard.php`, každých 5 s) kontroluje heard přes analyzer, stahuje regiony a uklízí staré zprávy.
- **BLE klient** (`/ble`) má data v IndexedDB prohlížeče. Přihlášený uživatel si je může synchronizovat na server.

## Požadavky

- **Server:** PHP 8.3 (CLI i web) s rozšířeními `pdo_mysql`, `curl`, `mbstring`, `openssl`, `fileinfo`.
- **Databáze:** MariaDB 10.6+ / MySQL 8.
- **Web server:** Apache 2.4 (`mod_headers`, `mod_expires`) nebo jiný. DocumentRoot musí mířit na `public/`.
- **systemd** pro worker a timer.
- **HTTPS:** nutné pro notifikace v prohlížeči, Web Bluetooth a PWA.
- **Home Assistant** s integrací meshcore-ha a long-lived tokenem administrátora. Pro samotný režim `/ble` není potřeba.

## Instalace v Dockeru (nejjednodušší)

Klient spolu s [meshcore-server](https://github.com/pmalecek/meshcore-server) a databází nainstaluje jeden příkaz,
viz [meshcore-stack](https://github.com/pmalecek/meshcore-stack):

```bash
curl -fsSL https://raw.githubusercontent.com/pmalecek/meshcore-stack/main/install.sh | bash
```

Image klienta (`Dockerfile`) má tři role: `web` (výchozí), `worker` a `heard`. Nastavuje se proměnnými
prostředí `MC_…` (`MC_DB_HOST`, `MC_DB_NAME`, `MC_DB_USER`, `MC_DB_PASSWORD`, `MC_BACKEND`, `MC_SERVER_URL`,
`MC_SERVER_TOKEN`, `MC_HA_URL`, `MC_HA_TOKEN`, `MC_TIMEZONE`, `MC_NODE_NAME`…; ke každé lze použít i `…_FILE`).
Mají přednost před `config.local.php`. Databáze se při startu založí nebo převede sama.

## Instalace bez Dockeru

```bash
# 1) soubory
git clone https://github.com/pmalecek/meshcore-klient.git /var/www/meshcore-klient
cd /var/www/meshcore-klient

# 2) databáze a uživatel
mariadb -e "CREATE DATABASE meshcore CHARACTER SET utf8mb4 COLLATE utf8mb4_uca1400_ai_ci;
            CREATE USER 'meshcore'@'localhost' IDENTIFIED BY 'ZMEN_HESLO';
            GRANT ALL ON meshcore.* TO 'meshcore'@'localhost';"
mariadb meshcore < sql/schema.sql

# 3) konfigurace: databáze, adresa HA a long-lived token
#    (HA → Profil → Zabezpečení → Dlouhodobé přístupové tokeny)
cp config/config.local.php.example config/config.local.php
nano config/config.local.php

# 4) práva
mkdir -p data/backgrounds
chown -R www-data:www-data /var/www/meshcore-klient
chmod 640 config/config.local.php

# 5) první spuštění workeru ručně (Ctrl+C ukončí)
sudo -u www-data php bin/worker.php -v

# 6) worker a timer jako služby (cestu v unitách uprav, pokud je jiná než /var/www/meshcore-klient)
cp deploy/meshcore-worker.service deploy/meshcore-heard.service deploy/meshcore-heard.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now meshcore-worker meshcore-heard.timer
journalctl -u meshcore-worker -f

# 7) uživatel + TOTP (QR kód v terminálu: apt install qrencode)
php bin/user.php add admin
php bin/user.php passwd admin      # volitelně i heslo (neinteraktivně: add admin --password=…)

# 8) web server – viz deploy/apache-vhost.conf.example
a2enmod headers expires
```

Pak otevři `https://tvuj-server/`. Bluetooth klient je na `https://tvuj-server/ble/`.

Další verze nainstaluješ jedním příkazem `sudo bin/update.sh` – stáhne nejnovější vydání z GitHubu,
zazálohuje soubory i databázi, spustí migrace a restartuje worker (viz [Aktualizace](#aktualizace)).

Na starší MariaDB (bez `utf8mb4_uca1400_ai_ci`) nahraď v `sql/schema.sql` a `sql/migrations/*.sql`
collation za `utf8mb4_unicode_ci`.

## Konfigurace

Výchozí hodnoty jsou v `config/config.php` (neupravuj ho). Vlastní hodnoty patří do `config/config.local.php`,
který se do gitu nedostane. Nejdůležitější volby:

| Klíč | Význam |
|---|---|
| `ha.url`, `ha.token` | adresa Home Assistantu a long-lived token |
| `ha.entry_id` | máš-li v HA víc companionů, omezí klienta na jeden |
| `analyzer.url` | CoreScope analyzer pro heard (výchozí `https://analyzer.meshcore.cz`) |
| `analyzer.node_name` | jméno companionu, jak ho vidí analyzer (přesnější párování) |
| `analyzer.own_observers` | vlastní observery, které se do heard nepočítají |
| `ble.public_heard` | povolit kontrolu heard i v `/ble` bez přihlášení (s limity na IP a zařízení) |
| `app.timezone` | časová zóna |
| `app.home` | `[lat, lon]` companionu pro mapu, když ji HA nevystavuje |
| `app.dedup_window` | okno pro skrývání duplicitních zpráv (s) |

## Správa uživatelů

```bash
php bin/user.php add <jmeno>       # vytvoří uživatele a vypíše TOTP
php bin/user.php reset <jmeno>     # nový TOTP klíč
php bin/user.php passwd <jmeno>    # nastaví heslo
php bin/user.php nopasswd <jmeno>  # zruší heslo (jen kód)
php bin/user.php delete <jmeno>
php bin/user.php list
```

Každý kód TOTP jde použít jen jednou. Po 5 neúspěšných pokusech z jedné IP následuje 15minutová blokace. Session platí 14 dní.

## Aktualizace

Nejjednodušší je skript, který zjistí nejnovější vydání na GitHubu a provede všechno potřebné
(funguje pro instalaci z gitu i z rozbaleného ZIPu/archivu, Linux i macOS):

```bash
sudo bin/update.sh --check     # jen ukáže, jestli je nová verze (a co se změnilo)
sudo bin/update.sh             # záloha souborů a DB do data/backups, stažení, migrace, restart workeru
sudo bin/update.sh --version=v1.0.17   # konkrétní verze
```

Skript nepřepíše `config/config.local.php` ani `data/`, soubory vrátí původnímu vlastníkovi (např. www-data),
spustí `bin/migrate.php` a restartuje službu `meshcore-worker`. U instalace z archivu si verzi pamatuje
v souboru `.version`. Další volby: `--yes`, `--force`, `--prune` (smaže soubory, které ve vydání už nejsou),
`--no-backup`, `--no-restart` – viz `bin/update.sh --help`.

Ručně (instalace z gitu):

```bash
git pull
php bin/migrate.php            # spustí jen nové migrace (eviduje je v tabulce schema_migrations)
systemctl restart meshcore-worker
```

Po každé aktualizaci je potřeba restartovat worker – jinak dál běží se starým kódem.

Když na GitHubu vyjde nová verze, klient to nenápadně ukáže: modrá tečka u tlačítka menu a v menu položka
„Nová verze …“ s postupem aktualizace. Kontroluje se nejvýš jednou za 12 hodin. Nainstalovanou verzi bere
ze souboru `.version` (zapisuje ho `bin/update.sh` i meshcore-stack), u instalace z gitu z tagu.

`php bin/migrate.php` u starší instalace bez evidence poprvé projde všechny migrace (jsou psané tak, aby šly
spustit opakovaně) a zaeviduje je. Na prázdné databázi nahraje `sql/schema.sql`. Ručně jde migrace spustit
i postaru (`mariadb meshcore < sql/migrations/…`), jen se pak nezaevidují.

## Poznámky k Home Assistantu

- **Administrátor:** token musí patřit administrátorovi HA. Přidávání kanálů, vzdálená správa a opakování DM
  používají službu `meshcore.execute_command`.
- **Bez úprav HA:** klient v HA nic nepřidává ani nemění. Stav zařízení drží přes `render_template`,
  události přes WebSocket.
- **Limit provozu:** meshcore-ha v režimu **Governed** omezuje vlastní zprávy. Lane „messages“ má výchozí zásobu 10
  a doplňuje se 60 za hodinu. Klient na to umí čekat. Hodnoty lze změnit jen úpravou
  `GOVERNED_LANES` v `custom_components/meshcore/traffic.py` a aktualizace integrace je přepíše.
- **Historie:** začne se plnit od spuštění workeru, starší zprávy z HA se nepřenášejí.

## Napojení na meshcore-server

Místo Home Assistantu může klient brát data z [meshcore-server](https://github.com/pmalecek/meshcore-server).
Na serveru vytvoř token a v `config/config.local.php` nastav:

```bash
meshcore-server token create meshcore-klient --scope admin
# server v Dockeru:
docker compose exec meshcore-server meshcore-server token create meshcore-klient --scope admin
```

Token se zobrazí jen jednou. Oprávnění `admin` je potřeba kvůli sdílení klíče kanálu (export), na ostatní stačí `write`.

```php
'backend' => 'server',
'server'  => ['url' => 'http://192.168.1.50:8080', 'token' => 'mcs_…', 'reader' => 'klient'],
```

Pak spusť migraci `sql/migrations/014_meshcore_server.sql` (u nové instalace není potřeba) a restartuj worker.

- Worker drží WebSocket se serverem a zprávy, kontakty a kanály zrcadlí do databáze klienta. Po výpadku
  pokračuje od poslední zpracované události, při prvním spuštění stáhne historii za `backfill_days` dní.
- **Odesílání, opakování DM, frontu a regiony kanálů řeší server.** Klientská fronta, opakování DM
  a ukazatel limitu provozu se v tomto režimu nepoužívají.
- **Nepřečtené** se synchronizují se serverem (čtenář `reader`), takže počty sedí na všech zařízeních.
- **Heard:** u odeslané zprávy do kanálu je vidět počet opakování, která slyšel companion (ze serveru),
  i počet observerů z analyzeru.
- Kontakty v companionu jsou v záložce Kontakty, ostatní uzly, které server slyšel, mezi slyšenými uzly.
  Plný companion uvolňuje místo sám server.
- **Room servery a repeatery** (meshcore-server 0.11+): přihlášení do roomu (heslo si může uložit server
  a po výpadku se přihlásí sám), příspěvky se jmény autorů, stav uzlu a příkazy (verze, čas, jméno, poloha,
  advert, restart). Příkazy na uzlu vyžadují token s oprávněním `admin`.
- **Regiony kanálů a kontaktů** drží server (region u kontaktu a „bez regionu“ vyžadují meshcore-server 0.13+).
- **Reakce:** server zná čas odeslání zprávy, ze kterého se počítá otisk zprávy. V režimu HA ho worker bere
  ze surových událostí (`meshcore_raw_event`), takže reagovat jde v obou režimech – v DM i v kanálech –
  na zprávy přijaté od této verze. U starších zpráv se přijaté reakce přiřadí podle času přijetí.
- **Sledování uzlů** (meshcore-server 0.14+): v informacích o kontaktu tlačítko Sledovat. Server se repeaterů
  a room serverů jednou za 30 min ptá na stav (baterie, šum, provoz), klientů na telemetrii. V Zařízeních je
  vidět online/offline, hodnoty i graf baterie za 30 dní; tlačítkem Zjistit teď se server zeptá hned.
- **Trace, zjištění cesty a import vizitky** vyžadují meshcore-server 0.15+. Klíč kanálu ke sdílení vydá server
  jen tokenu s oprávněním `admin`.

## Struktura

```
bin/        worker.php (služba), heard.php (timer), user.php (uživatelé), migrate.php (schéma DB), dedup.php
config/     config.php (výchozí + proměnné MC_…), config.local.php.example (vzor vlastní konfigurace)
deploy/     systemd unity, příklad Apache vhostu
docker/     entrypoint a konfigurace Apache/PHP pro Dockerfile
public/     web (DocumentRoot), ble/ (Bluetooth klient, PWA), assets/ (JS, CSS, knihovny)
src/        PHP třídy
sql/        schema.sql (nová instalace), migrations/ (aktualizace)
```

## Licence

Kód klienta je pod licencí MIT (viz [LICENSE](LICENSE)). Přibalené knihovny mají vlastní licence:

- [Bootstrap](https://getbootstrap.com/) a [Bootstrap Icons](https://icons.getbootstrap.com/): MIT.
- [jQuery](https://jquery.com/): MIT.
- [Leaflet](https://leafletjs.com/): BSD-2-Clause.
- [meshcore.js](https://github.com/liamcottle/meshcore.js): MIT.

Mapové podklady pocházejí z © přispěvatelů [OpenStreetMap](https://www.openstreetmap.org/copyright).
