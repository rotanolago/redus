defmodule Redus.Repo.Migrations.AddParticipantHistoryBoundary do
  use Ecto.Migration

  def change do
    alter table(:participants) do
      add :history_after_id, :integer, null: false, default: 0
    end
  end
end
