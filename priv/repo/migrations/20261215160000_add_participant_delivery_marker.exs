defmodule Redus.Repo.Migrations.AddParticipantDeliveryMarker do
  use Ecto.Migration

  def up do
    alter table(:participants) do
      add :last_delivered_message_id, :integer, null: false, default: 0
    end

    execute """
    UPDATE participants
    SET last_delivered_message_id = last_read_message_id
    """
  end

  def down do
    alter table(:participants) do
      remove :last_delivered_message_id
    end
  end
end
