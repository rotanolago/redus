defmodule Redus.Repo.Migrations.AddGroupCreatorToParticipants do
  use Ecto.Migration

  def change do
    alter table(:participants) do
      add :group_creator, :boolean, null: false, default: false
    end

    create unique_index(:participants, [:family_id, :conversation_id],
             where: "group_creator = 1",
             name: :participants_one_group_creator
           )
  end
end
