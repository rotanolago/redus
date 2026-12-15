defmodule Redus.Repo.Migrations.CreateChatImages do
  use Ecto.Migration

  def change do
    create table(:member_avatars, primary_key: false) do
      add :member_id, references(:members, on_delete: :delete_all), primary_key: true, null: false
      add :version, :string, null: false
      add :data, :binary, null: false
    end

    create table(:message_photos, primary_key: false) do
      add :message_id, references(:messages, on_delete: :delete_all),
        primary_key: true,
        null: false

      add :width, :integer, null: false
      add :height, :integer, null: false
      add :data, :binary, null: false
    end
  end
end
