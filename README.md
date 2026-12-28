# Redus

Redus is self-hosted text messaging for families. Members sign in with a family-specific username and password, without a phone number or email address. Family admins use a separate email-and-password panel. Multiple families can share a server without sharing accounts or chats.

## Run locally

With Elixir, Erlang/OTP, and libvips installed, open Terminal and change to the Redus directory (the one containing `mix.exs`). On macOS, install the image tools with `brew install vips`. On Debian, install `libvips-tools` and `libheif-plugin-libde265`. Run this once to install dependencies, create the SQLite database, and build assets:

```sh
mix setup
```

Create your first family and admin using the interactive Bash script:

```sh
./provision-admin.sh
```

The script prompts for a family slug, family name, admin email, and an admin password (12–72 bytes). The password is not displayed while typing. Press Enter to accept the defaults: `demo`, `Demo Family`, and `admin@example.test`. You can also set `FAMILY_SLUG`, `FAMILY_NAME`, and `ADMIN_EMAIL` in the environment to change the prompt defaults.

Start the app:

```sh
mix phx.server
```

Open the [local admin panel](http://localhost:4000/f/demo/admin/login), sign in with `admin@example.test` and your password, and generate a signup link. If you chose a different family slug or email, use those in the URL and sign-in form instead. Once you approve a member's request, they can sign in from the [local home page](http://localhost:4000/) using their family slug, username, and password.

On later starts, just run `mix phx.server`. After updating Redus, stop the running server, run `mix ecto.migrate`, then start it again with `mix phx.server`. Refreshing the browser or relying on live code reloading does not start newly added background services, such as the image processor. No Docker or separate database server is needed. Local data lives in `data/redus_dev.sqlite3`; `mix test` uses a separate database under `tmp/`.

If running outside Docker on a shared host, set `PLUG_TMPDIR` to a directory owned by the Redus process with permissions `0700`. Redus temporarily stages uploads there before processing them.

## Message status

Your outgoing messages show delivery checks next to their timestamp:

| Checks | Status |
| --- | --- |
| One gray check | Sent: saved by the server. |
| Two gray checks | Received: the recipient's connected app has acknowledged synchronization. |
| Two orange checks | Read: the recipient has opened the conversation while the app is visible. |

Receiving a push notification alone does not confirm message synchronization or
reading. Receipt state is shared across a member's signed-in sessions. In groups,
both checks change only after all eligible recipients have received or read the
message; members who joined after it was sent do not count.

## User and admin routes

Replace `:family_slug` with the slug chosen when provisioning the family, such as `rivera`. Use `http://localhost:4000` for local development or your HTTPS hostname in production. There is no public family directory or family signup form.

### Members

| Route | What it does |
| --- | --- |
| `GET /` | Opens the member sign-in form with family slug, username, and password. If already signed in as a member, it opens that family's chat instead. |
| `POST /login` | Signs the member in from the home page and opens their family's chat. |
| `GET /f/:family_slug/login` | Opens the member sign-in form. Approved members sign in with their username and password. |
| `GET` / `POST /request-password-reset` | Opens and submits **Forgot your password?** using a family slug and username. It does not disclose whether the account exists. |
| `GET /f/:family_slug/join#<token>` | Opens the signup form from an invite link created by a family admin. New members must be approved before they can sign in. |
| `GET /f/:family_slug/reset#<token>` | Opens the password reset form from a link created by a family admin. The link can be used once and expires in 30 minutes. |
| `GET /f/:family_slug/chat` | Opens the signed-in member's chat list, where they can start direct conversations or create groups. |
| `GET /f/:family_slug/chat/:conversation_id` | Opens a specific direct or group conversation. Only current participants can access it, and new group members only see messages sent after they joined. |
| `POST /f/:family_slug/logout` | Ends the member session when they sign out from the app. |

The sign-in, signup, and reset forms submit with `POST` to the same paths. Use the complete invite or reset link, including the `#<token>` part. The chat uses these private image routes automatically:

| Route | What it does |
| --- | --- |
| `GET /f/:family_slug/media/avatars/:member_id/:version` | Loads a member's avatar for signed-in, approved members of the same family. |
| `GET /f/:family_slug/media/photos/:message_id` | Loads an attached photo only if the signed-in member can read its message. |

### Family admins

| Route | What it does |
| --- | --- |
| `GET /f/:family_slug/admin/login` | Opens the separate admin sign-in form, which submits email and password with `POST` to the same path. |
| `GET /f/:family_slug/admin` | Opens the signed-in admin's panel for that family. |
| `POST /f/:family_slug/admin` | Handles panel actions: create or revoke a signup link, approve, reject or suspend members, generate a password reset link, dismiss a reset request, or delete a group and its messages. |
| `POST /f/:family_slug/admin/logout` | Ends the admin session when they sign out of the panel. |

An admin session alone does not grant access to chat or private images. To use the messenger, sign in separately as an approved member. New families are created by the server operator, not from the web panel.

## Deploy with Docker Compose

1. Copy `.env.example` to `.env`, restrict its permissions (`chmod 600 .env`), and set `PHX_HOST` to the public hostname. Generate `SECRET_KEY_BASE` with `openssl rand -hex 64`.
2. Build the image, run migrations, and launch the app:

   ```sh
   docker compose build app
   docker compose run --rm app bin/migrate
   docker compose up -d app
   ```

3. Configure an HTTPS reverse proxy on the same host. The Compose app port binds to loopback. The proxy must preserve the public host, set `X-Forwarded-Proto` to the actual request scheme, and handle WebSocket upgrades. For example, with Caddy:

   ```caddyfile
   chat.example.org {
     reverse_proxy 127.0.0.1:4000 {
       header_up X-Redus-Client-IP {remote_host}
     }
   }
   ```

   Set `TRUST_PROXY_CLIENT_IP=true` in `.env` and recreate the app if your trusted proxy **overwrites** `X-Redus-Client-IP` as shown. Never enable it if clients can reach the app directly or supply that header unchanged. Otherwise the application rate-limits by the proxy's IP.

## Deploy to Fly.io

Redus uses SQLite, so this configuration runs one Machine in one region with a persistent Fly Volume. Do not scale it to multiple Machines or regions; each Machine would have a separate database.

1. Install `flyctl`, sign in, and create an app with a globally unique name:

   ```sh
   fly apps create redus-yourname
   ```

   Set that name in `fly.toml` in place of `redus`, and set `primary_region` to your preferred Fly region.
2. Create the persistent volume in Frankfurt (`fra`):

   ```sh
   fly volumes create redus_data --region fra --size 1
   ```

3. Configure the app hostname and a secret key:

   ```sh
   fly secrets set PHX_HOST=redus-yourname.fly.dev SECRET_KEY_BASE="$(openssl rand -hex 64)"
   ```

   Web Push is optional; configure `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, and `VAPID_SUBJECT` with `fly secrets set` if you use it.
4. Deploy:

   ```sh
   fly deploy
   ```

   The server runs pending Ecto migrations at startup against the mounted volume. The volume survives deployments, but it is tied to its region and Machine; take independent database backups and do not treat Fly's volume snapshots as the only backup.

## Provision a family

Choose a lowercase family slug and pipe a password of 12–72 bytes into the release command. For example, in Bash:

```bash
read -rs -p 'Admin password: ' admin_password; printf '\n'
printf '%s\n' "$admin_password" | docker compose run --rm -T \
  -e FAMILY_SLUG=rivera -e FAMILY_NAME='Rivera Family' \
  -e ADMIN_EMAIL=admin@example.org app bin/redus eval 'Redus.Release.provision()'
unset admin_password
```

Admins sign in at `https://chat.example.org/f/rivera/admin/login`. Generate a signup link and share it with your family. After a member requests access, approve them in the panel. Members can sign in from `https://chat.example.org/` or their family-specific sign-in link.

Members who forget their password can select **Forgot your password?** and enter their family slug and username. The admin panel shows one pending request per account under **Password reset requests**. An admin can dismiss it or generate a link and share it privately. Redus does not send the link automatically; it expires in 30 minutes and can be used once. To recover an admin account, rerun provisioning with the same slug and email and a new password. This invalidates that admin's existing sessions.

## Install Redus and enable notifications

Open Redus over HTTPS (`http://localhost` also works for local development). Select **Install Redus** when the browser offers it, or use its install menu. On iPhone or iPad, use **Share → Add to Home Screen**, then open Redus from that icon. Notifications on iPhone and iPad require the installed web app and iOS/iPadOS 16.4 or newer. Offline, Redus displays a reconnect page; it does not cache private chats, photos, or the admin panel.

Web Push is optional. As the server operator, run `mix web_push.gen.vapid` from the project directory after fetching dependencies. Copy the generated keys to `VAPID_PUBLIC_KEY` and `VAPID_PRIVATE_KEY`, and set `VAPID_SUBJECT` to a contact such as `mailto:admin@example.org`. Use the same keys across restarts and keep the private key in your restricted `.env` or process environment. After migrating an existing database, recreate the Compose app container or restart Phoenix with these variables. If you replace the VAPID keys, members must enable notifications again.

Signed-in members can select **Enable notifications** in chat on each device. Redus sends a generic alert when that device is in the background or closed. The alert opens Redus and uses the existing session to reach the chat list. Disable notifications in the app or revoke permission in browser settings; signing out ends the subscription for that session. Delivery is best effort, and a notification already queued by the browser's provider may still appear as you switch to the foreground or sign out.

The server needs outbound HTTPS access to the browser's push provider. Redus supports the registered endpoints for Firebase Cloud Messaging, Mozilla Push, and Apple Web Push. These providers receive delivery metadata, but the alert contains no member names, chat names, message text, or photos.

## Upgrade and back up

Redus stores its SQLite database in the `redus_data` Compose volume. Run one app container per database, and keep the volume on local storage. Do not remove the volume during upgrades. Back up first, then stop the app, build the new image, run `bin/migrate` as above, and start the app again. Keep `.env` and database backups private and backed up separately.

Use SQLite's backup command for a consistent snapshot while the app is running. Do not copy only the live database file: uncheckpointed writes may still be in the WAL.

```sh
umask 077
docker compose exec -T app sh -c '
  set -eu
  backup=$(mktemp)
  trap "rm -f -- \"$backup\"" EXIT
  sqlite3 -readonly -bail "$DATABASE_PATH" ".backup $backup"
  cat "$backup"
' > redus-backup.sqlite3
```

Restore into a fresh instance with an empty volume, before running migrations or starting the app:

```sh
docker compose build app
docker compose run --rm -T app sh -c '
  set -eu
  umask 077
  test ! -e "$DATABASE_PATH"
  cat > "$DATABASE_PATH"
' < redus-backup.sqlite3
docker compose run --rm app bin/migrate
docker compose up -d app
```

Messages are encrypted in transit with HTTPS, **not end to end**. Operators with database or backup access can read them. Use **Add members** inside a group chat to add approved members of your family. New participants only see messages sent after they join.

Direct and group chats show an unread count for messages from other people, including photos. Opening a chat in a visible tab marks messages through the latest one shown as read; updates received while the tab is hidden stay unread until you return to that chat. Your read state is shared across devices. After migrating an existing database, visible messages from other people initially count as unread.

Either participant can delete a direct conversation. Group creators can delete their groups from chat, and family admins can delete any group in their family from the **Groups** section of the admin panel, including older groups with no recorded creator. Deleting a chat permanently removes every message from the live database for everyone. It doesn't remove copies from earlier backups.

Use **Edit avatar** to manage your profile picture, or **Attach photo** in a chat to send one photo with an optional caption. Redus accepts JPEG, PNG, WebP, and iPhone HEIC images up to 10 MB, stores resized WebP copies in SQLite, and strips source metadata such as GPS location. Photos follow the conversation's history permissions and are removed from the live database when the chat is deleted. Existing backup commands include avatars and photos, so heavy photo use will grow the database and backups.

## Human-auditable refactoring

The shared Copilot skill in
[`.github/skills/human-auditable-refactor/SKILL.md`](.github/skills/human-auditable-refactor/SKILL.md)
guides behavior-preserving reviews with explicit access checks, transactions,
side effects and focused tests. Invoke it in Copilot CLI with a scope:

```text
/human-auditable-refactor Review the chat receipt flow without changing behavior
```

It favors small, explainable changes over blanket rewrites and excludes generated
files and dependencies. It is a maintainability review, not a vulnerability audit.

