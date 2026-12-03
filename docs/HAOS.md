# Home Assistant: backups to Google Drive

The repo builds the Home Assistant OS **VM** (`tofu/haos.tf`). Home
Assistant's own configuration (integrations, devices, automations, add-ons)
isn't managed in code: it lives inside HAOS, so its backups are what bring
it back. They go to your Google Drive, off the node, using Home Assistant's
built-in Google Drive integration and backup scheduler. Nothing here touches
ZFS.

These steps happen in Home Assistant's web UI and the Google Cloud console,
which have no API this repo can drive, so they're manual, once.

## One-time setup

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
3. Open `http://homeassistant.local:8123`. On the first screen choose
   **Restore from backup**, upload the file, and enter the encryption key
   from Bitwarden (`haos/backup-encryption-key`).
4. Home Assistant restores everything, including the Google Drive
   integration and the backup schedule, so backups carry on from there.
