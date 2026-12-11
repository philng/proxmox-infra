# Tandoor Recipes

[Tandoor Recipes](https://tandoor.dev) is the recipe manager, meal planner
and shopping list, with nutrition per ingredient from USDA FoodData Central.
It runs in **CT 102 `tandoor`** (`tofu/tandoor.tf`): Debian 13, unprivileged,
2 cores, 2 GB RAM, a 16 GB disk on `local-lvm`, VLAN 50 with its address
from UniFi.

| | |
|---|---|
| On the LAN | `http://tandoor.home.arpa` |
| On your tailnet | `https://tandoor.<tailnet>.ts.net` (HTTPS through `tailscale serve`, never Funnel) |
| Login | `philng` (`admin_user`), password `tandoor/admin-password` in Bitwarden (also in your vault's Homelab folder after `scripts/vault-logins.sh`) |
| Settings in the repo | `ansible/inventory/host_vars/tandoor/tandoor.yml` |

Sign-ups are off. To add someone to your space, invite them from Tandoor
(*Space settings → Invite*).

## How it's built

Inside the container (`playbooks/tandoor.yml`):

- **PostgreSQL** from Debian's packages, with a `tandoor` database and login.
  Its password is `tandoor/db-password`; Debian's automatic security updates
  cover it.
- **Tandoor's official image** (`docker.io/vabene1111/recipes`, the version in
  `tandoor_version`), run by **Podman** as the systemd service `tandoor` from
  a Quadlet file (`/etc/containers/systemd/tandoor.container`). It shares the
  container's network: it reaches PostgreSQL on `127.0.0.1` and serves
  port 80.
- **Settings** in `/etc/tandoor/tandoor.env` (mode 0600), written from the repo
  and Bitwarden: the Django key (`tandoor/secret-key`), the database login,
  the names it answers to (`tandoor.home.arpa`, the tailnet name), the time
  zone, and the USDA key.
- **Files:** recipe photos in `/var/lib/tandoor/mediafiles`, the database in
  `/var/lib/postgresql`. All on the container's own disk on `local-lvm`;
  nothing on ZFS, no bind mounts.
- **Firewall** (once `proxmox_firewall_enabled` is on): port 80 from the home
  LAN, plus SSH, like the other guests.

```sh
source scripts/load-secrets.sh && cd ansible
VIA_LAN=1 ansible-playbook playbooks/tandoor.yml --check --diff
VIA_LAN=1 ansible-playbook playbooks/tandoor.yml --diff
```

Re-running changes nothing unless the repo or Bitwarden did. Inside the
container: `systemctl status tandoor`, `journalctl -u tandoor -f`.

## Nutrition (USDA FoodData Central)

```sh
VIA_LAN=1 ansible-playbook playbooks/tandoor-nutrition.yml
```

1. Loads Tandoor's **Open Data** set (`tandoor_open_data_version: en`) into
   your space: about 390 everyday foods with calories, protein, fat and
   carbohydrates, nearly all linked to their FoodData Central entry, plus
   units, unit conversions, shopping categories and stores. Nothing that's
   already there is changed.
2. Adds the extra nutrients in `tandoor_extra_nutrients` (fiber, sugars,
   saturated fat, sodium), each tied to its USDA nutrient number.
3. Asks Tandoor to fetch every linked food's full nutrients from FoodData
   Central, which fills in the extra ones too.

Step 3 needs your own free API key: Tandoor's built-in `DEMO_KEY` allows only
50 lookups a day. Sign up at <https://fdc.nal.usda.gov/api-key-signup> (name
and email; the key arrives by email), then:

```sh
scripts/setup-bitwarden.sh        # paste it at "USDA FoodData Central API key"
scripts/apply.sh                  # tofu picks up the new secret's ID
cd ansible
VIA_LAN=1 ansible-playbook playbooks/tandoor.yml               # gives Tandoor the key
VIA_LAN=1 ansible-playbook playbooks/tandoor-nutrition.yml
```

The playbook makes a short-lived API token for this and deletes it
afterwards. If USDA's limit (1,000 an hour with your key) is hit, run it
again later and it carries on. A second run with nothing left to do changes
nothing.

**New ingredients** you add later: open the food in Tandoor (*Foods*), search
FoodData Central from its *Properties* section, pick the match, and Tandoor
fills in every nutrient. A recipe's nutrition is the sum of its ingredients'.

Values come from FoodData Central as they are. If USDA has no value for a
nutrient on a food, Tandoor records 0, so a 0 can also mean "not measured".

## Backups

Every night at 03:30, `tandoor-backup.timer` writes a database dump
(`tandoor-db-<date>.dump`) and a copy of the photos
(`tandoor-media-<date>.tar.gz`) to `/var/backups/tandoor`, and deletes ones
older than 14 days (`tandoor_backup_keep_days`). `playbooks/tandoor.yml` also
backs up before it changes Tandoor's version. Run one by hand with
`tandoor-backup` inside the container.

Every Sunday at 04:30 (`tandoor_drive_schedule`), `tandoor-drive-copy.timer`
copies the newest one, encrypted, to Google Drive (`Backups/tandoor`, kept 60
days, `tandoor_drive_keep_days`) with drive-backup ([BACKUPS.md](BACKUPS.md)).
The local copies cover a bad update or a mistake; the Drive copies cover a
failed disk or server.

**Restoring** (inside the container: `pct enter 102`):

```sh
systemctl stop tandoor
ls /var/backups/tandoor                                   # pick a date
runuser -u postgres -- pg_restore --clean --if-exists -d tandoor /var/backups/tandoor/tandoor-db-<date>.dump
tar -C /var/lib/tandoor -xzf /var/backups/tandoor/tandoor-media-<date>.tar.gz
systemctl start tandoor
```

## Updating

The image is pinned. Change `tandoor_version` in
`ansible/inventory/host_vars/tandoor/tandoor.yml` (releases:
<https://github.com/TandoorRecipes/recipes/releases>) and run
`playbooks/tandoor.yml`: it backs up, pulls the new image and restarts
Tandoor, which migrates its database as it starts. PostgreSQL and the rest of
Debian update with `playbooks/updates.yml` like the other containers.

## Later: HTTPS with your own domain

If a reverse proxy with a real domain arrives (say
`https://recipes.<domain>`), Tandoor only needs that name added to
`tandoor_names` and `tandoor_origins` in `playbooks/tandoor.yml` (its
`ALLOWED_HOSTS` and `CSRF_TRUSTED_ORIGINS`), and an AdGuard rewrite from
`recipes.<domain>` to the proxy. The proxy forwards to
`http://tandoor.home.arpa`. Nothing else here changes.

## Rebuilding

Part of the README's "Rebuilding from scratch": `scripts/apply.sh` creates the
container, then `lxc-guests.yml`, `users.yml`, `tailscale.yml`,
`tandoor.yml` and `tandoor-nutrition.yml`. A rebuilt Tandoor starts empty.
The nightly backups live on the container's own disk, so they only help
when that disk survives; copy one off the server first if you're rebuilding
on purpose, then restore it (above). Manual, once: the USDA key
signup, and a DHCP reservation for the container's MAC in UniFi
(`scripts/hosts.sh` lists it).
