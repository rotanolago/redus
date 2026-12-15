defmodule Redus.Repo.Migrations.CreatePushSubscriptions do
  use Ecto.Migration

  def change do
    create table(:push_subscriptions) do
      add :member_token_id, references(:member_tokens, on_delete: :delete_all), null: false
      add :endpoint, :text, null: false
      add :p256dh, :string, null: false
      add :auth, :string, null: false
    end

    create unique_index(:push_subscriptions, [:endpoint])
    create unique_index(:push_subscriptions, [:member_token_id])
  end
end
