---
name: shark-dinner
description: Generate a local Redus demo of a shark family planning dinner, with groups, direct chats, and openly licensed sea-life avatars.
disable-model-invocation: true
---

# Shark family dinner

Generate original, friendly dinner-planning conversations for a shark family.
Use the bundled seed and OpenMoji's openly licensed sea-life illustrations,
not copyrighted fictional characters. Keep every group and direct chat at or
below 20 messages. Preserve existing databases, backups, and credentials.

```sh
umask 077
mix run --no-start .github/skills/shark-dinner/seed.exs \
  data/shark-dinner.sqlite3 data/shark-dinner-credentials.txt
```

Both output paths must be new. This development-only script requires `curl`,
`vips` (SVG/WebP support), and `sqlite3`. It downloads only fixed public artwork
URLs; no local data or credentials are sent to any image repository. Download
and image conversion failures abort before creating the database.

The artwork source, authors, license, and modifications are documented in
[ATTRIBUTION.md](ATTRIBUTION.md). Keep that attribution with any distributed
demo and preserve the CC BY-SA 4.0 license on derived avatars.

Verify SQLite integrity, foreign keys, avatar coverage, and per-conversation
message counts. Verify sign-in and authenticated avatar access. To preview
without changing the current local database, use a free local port:

```sh
mix run --no-start .github/skills/shark-dinner/serve.exs \
  data/shark-dinner.sqlite3 4001
```

Never stop an unrelated process, overwrite a live SQLite database, or change
production/Fly data. If replacing the default local database is explicitly
requested, stop its server first, take a fresh SQLite `.backup` (not a raw file
copy), verify it, and restore the new database only while no process uses the
old database or its WAL. Never overwrite backups.

Report the demo URL, family `sharks`, member `Baby_Shark`, credentials-file
path, and skill invocation. Do not commit databases, credentials, or downloads.
