# Redus

Redus is self-hosted text messaging for families. Members sign in with a family-specific username and password, without a phone number or email address. Family admins use a separate email-and-password panel. Multiple families can share a server without sharing accounts or chats.

## Run locally

With Elixir and Erlang/OTP installed, open Terminal and change to the Redus directory (the one containing `mix.exs`). Run this once to install dependencies, create the SQLite database, and build assets:

```sh
mix setup
```

In the **same terminal tab**, run this line by itself:

```sh
printf 'Admin password: '; read -rs admin_password; printf '\n'
```

Type your admin password (12–72 bytes) and press Enter. Terminal won't display what you type. Then run the following in that same tab to create your first family and admin:

```sh
printf '%s\n' "$admin_password" | \
  FAMILY_SLUG=rivera FAMILY_NAME='Rivera Family' ADMIN_EMAIL=admin@example.test \
  mix run --no-start -e 'Redus.Release.provision()'
unset admin_password
```

Start the app:

```sh
mix phx.server
```

Open the [local admin panel](http://localhost:4000/f/rivera/admin/login), sign in with `admin@example.test` and your password, and generate a signup link. Once you approve a member's request, they can use the [local member sign-in page](http://localhost:4000/f/rivera/login).

On later starts, just run `mix phx.server`. No Docker or separate database server is needed. Local data lives in `data/redus_dev.sqlite3`; `mix test` uses a separate database under `tmp/`.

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

## Provision a family

Choose a lowercase family slug and pipe a password of 12–72 bytes into the release command. For example, in Bash:

```bash
read -rs -p 'Admin password: ' admin_password; printf '\n'
printf '%s\n' "$admin_password" | docker compose run --rm -T \
  -e FAMILY_SLUG=rivera -e FAMILY_NAME='Rivera Family' \
  -e ADMIN_EMAIL=admin@example.org app bin/redus eval 'Redus.Release.provision()'
unset admin_password
```

Admins sign in at `https://chat.example.org/f/rivera/admin/login`. Generate a signup link and share it with your family. After a member requests access, approve them in the panel. Members sign in at `https://chat.example.org/f/rivera/login`. For a member who forgets their password, generate a reset link and share it privately; it expires in 30 minutes and can be used once. To recover an admin account, rerun provisioning with the same slug and email and a new password. This invalidates that admin's existing sessions.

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

Messages are encrypted in transit with HTTPS, **not end to end**. Operators with database or backup access can read them. Groups have a fixed participant list; create a new group when the lineup changes.

