# Home Assistant: onboarding, accounts and backups

The repo builds the Home Assistant OS **VM** (`tofu/haos.tf`) and does its
onboarding and accounts through Home Assistant's API
(`ansible/playbooks/haos.yml`). Home Assistant's own configuration
(integrations, devices, automations, add-ons) isn't managed in code: it
lives inside HAOS, so its backups are what bring it back. They go to your
Google Drive. Nothing here touches ZFS.

## Onboarding and accounts (automated)

```sh
source scripts/load-secrets.sh
scripts/apply.sh                                    # makes the passwords and Bitwarden IDs
cd ansible
VIA_LAN=1 ansible-playbook playbooks/haos.yml --check   # what it would do
VIA_LAN=1 ansible-playbook playbooks/haos.yml
```

It runs on the Proxmox node, finds the VM's address through the guest
agent, waits for Home Assistant to come up (first boot can take 20 minutes;
new installs serve it on port 80, older ones on 8123)
and then, skipping anything already done:

- creates the owner account (`haos_owner_username`, `haos_owner_name`), with
  the password tofu made, `haos/owner-password` in Bitwarden;
- sets language, country, currency, time zone and units from
  `haos_core_config`, and the map position: `haos/home-location` from
  Bitwarden if you saved one (`scripts/setup-bitwarden.sh`), otherwise
  Home Assistant's guess from your public IP on the first run;
- turns analytics off;
- creates, updates or deletes the extra accounts in `haos_users` /
  `haos_users_absent`, with passwords tofu keeps in Bitwarden
  (`haos/user/<name>/password`).

Settings are in `ansible/inventory/group_vars/proxmox/haos.yml`. Re-running
changes nothing when nothing changed. `-e haos_set_passwords=true` resets
the accounts' passwords (the owner's too) to the ones in Bitwarden.

If you ever onboard by hand with another username or password, the playbook
can't log in. It stops and says so: create a long-lived access token
(your profile > Security), save it with `scripts/setup-bitwarden.sh` as
`haos/api-token`, and run it again.

## Backups to Google Drive

These steps happen in Home Assistant's web UI and the Google Cloud console,
which have no API this repo can drive, so they're manual, once.

### One-time setup

1. **Google OAuth client** (Google Cloud console, about 5 minutes). Follow
   [the integration's page](https://www.home-assistant.io/integrations/google_drive/):
   create a project, enable the **Google Drive API**, set the Google Auth
   Platform audience to **External** and **Publish app** (otherwise the
   sign-in expires every 7 days), then create a **Web application** client
   with the redirect URI `https://my.home-assistant.io/redirect/oauth`.
   Google shows the client secret only once. Keep the client ID and secret
   in your Bitwarden vault.
2. **Add the integration.** In Home Assistant: *Settings > Devices & services
   > Add integration > Google Drive*, enter the client ID and secret, and sign
   in with your Google account. It makes a `Home Assistant` folder in your
   Drive and can only see files it creates there.
3. **Schedule the backups.** *Settings > System > Backups > Backup settings*
   (or *Set up automatic backups*): turn on automatic backups (daily), pick
   what to keep (e.g. the last 7), and tick **Google Drive** as a location
   next to *This system*.
4. **Save the encryption key.** Home Assistant encrypts backups with a key
   it shows as the *emergency kit*. Without it a backup can't be restored.
   Re-run `scripts/setup-bitwarden.sh` and paste it when it asks for
   `haos/backup-encryption-key`, so it lives in Bitwarden next to the rest.

## Restoring on a fresh VM

1. Create the VM as usual (`scripts/env-set.sh TF_VAR_haos_enabled true`,
   `playbooks/vm-media.yml`, `scripts/apply.sh`; see the README).
2. Download the newest backup (`.tar`) from the `Home Assistant` folder in
   Google Drive.
3. Don't run `playbooks/haos.yml` yet (it would do a fresh onboarding).
   Open `http://homeassistant.local` (`:8123` on installs older than
   2026.12). On the first screen choose
   **Restore from backup**, upload the file, and enter the encryption key
   from Bitwarden (`haos/backup-encryption-key`).
4. Home Assistant restores everything, including the Google Drive
   integration and the backup schedule, so backups carry on from there.
   Afterwards `playbooks/haos.yml` only checks the settings and accounts.
