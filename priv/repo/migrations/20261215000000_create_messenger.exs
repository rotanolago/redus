defmodule Redus.Repo.Migrations.CreateMessenger do
  use Ecto.Migration

  def change do
    create table(:families) do
      add :slug, :string, null: false
      add :name, :string, null: false
      add :invite_digest, :binary
    end

    create unique_index(:families, [:slug])

    execute """
            CREATE TABLE members (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              family_id INTEGER NOT NULL REFERENCES families (id),
              username TEXT NOT NULL,
              password_hash TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              CONSTRAINT valid_status CHECK (status IN ('pending', 'approved', 'rejected', 'suspended'))
            )
            """,
            "DROP TABLE members"

    create unique_index(:members, [:family_id, "lower(username)"], name: :members_family_username)
    create unique_index(:members, [:id, :family_id])

    create table(:admins) do
      add :family_id, references(:families), null: false
      add :email, :string, null: false
      add :password_hash, :string, null: false
    end

    create unique_index(:admins, [:family_id, "lower(email)"], name: :admins_family_email)

    create table(:member_tokens) do
      add :member_id, references(:members, on_delete: :delete_all), null: false
      add :digest, :binary, null: false
      add :purpose, :string, null: false
      add :expires_at, :utc_datetime, null: false
    end

    create unique_index(:member_tokens, [:digest])
    create index(:member_tokens, [:member_id, :purpose])

    create table(:admin_sessions) do
      add :admin_id, references(:admins, on_delete: :delete_all), null: false
      add :digest, :binary, null: false
      add :expires_at, :utc_datetime, null: false
    end

    create unique_index(:admin_sessions, [:digest])
    create index(:admin_sessions, [:admin_id])

    execute """
            CREATE TABLE conversations (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              family_id INTEGER NOT NULL REFERENCES families (id),
              name TEXT,
              direct_key TEXT,
              CONSTRAINT direct_or_group CHECK ((name IS NULL) <> (direct_key IS NULL))
            )
            """,
            "DROP TABLE conversations"

    create unique_index(:conversations, [:family_id, :direct_key])
    create unique_index(:conversations, [:id, :family_id])

    create table(:participants, primary_key: false) do
      add :family_id, references(:families), primary_key: true, null: false

      add :conversation_id, references(:conversations, with: [family_id: :family_id]),
        primary_key: true,
        null: false

      add :member_id, references(:members, with: [family_id: :family_id]),
        primary_key: true,
        null: false
    end

    create index(:participants, [:family_id, :member_id])

    # The adapter's migration DSL handles only two-column foreign keys.
    execute """
            CREATE TABLE messages (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              family_id INTEGER NOT NULL,
              conversation_id INTEGER NOT NULL,
              member_id INTEGER NOT NULL,
              body TEXT NOT NULL,
              inserted_at TEXT NOT NULL,
              updated_at TEXT NOT NULL,
              FOREIGN KEY (family_id, conversation_id, member_id)
                REFERENCES participants (family_id, conversation_id, member_id)
            )
            """,
            "DROP TABLE messages"

    create index(:messages, [:family_id, :conversation_id, :id])
  end
end
