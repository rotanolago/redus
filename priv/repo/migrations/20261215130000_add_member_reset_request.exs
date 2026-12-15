defmodule Redus.Repo.Migrations.AddMemberResetRequest do
  use Ecto.Migration

  def change do
    alter table(:members) do
      add :reset_requested_at, :utc_datetime
    end
  end
end
