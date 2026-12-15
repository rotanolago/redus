defmodule Redus.Repo.Migrations.AddParticipantReadMarker do
  use Ecto.Migration

  def change do
    alter table(:participants) do
      add :last_read_message_id, :integer, null: false, default: 0
    end
  end
end
