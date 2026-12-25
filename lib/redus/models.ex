defmodule Redus.Family do
  use Ecto.Schema

  schema "families" do
    field :slug, :string
    field :name, :string
    field :invite_digest, :binary, redact: true
  end
end

defmodule Redus.Member do
  use Ecto.Schema

  schema "members" do
    belongs_to :family, Redus.Family
    field :username, :string
    field :password_hash, :string, redact: true
    field :status, :string, default: "pending"
    field :reset_requested_at, :utc_datetime
  end
end

defmodule Redus.Admin do
  use Ecto.Schema

  schema "admins" do
    belongs_to :family, Redus.Family
    field :email, :string
    field :password_hash, :string, redact: true
  end
end

defmodule Redus.MemberToken do
  use Ecto.Schema

  schema "member_tokens" do
    belongs_to :member, Redus.Member
    field :digest, :binary, redact: true
    field :purpose, :string
    field :expires_at, :utc_datetime
  end
end

defmodule Redus.AdminSession do
  use Ecto.Schema

  schema "admin_sessions" do
    belongs_to :admin, Redus.Admin
    field :digest, :binary, redact: true
    field :expires_at, :utc_datetime
  end
end

defmodule Redus.PushSubscription do
  use Ecto.Schema

  schema "push_subscriptions" do
    belongs_to :member_token, Redus.MemberToken
    field :endpoint, :string, redact: true
    field :p256dh, :string, redact: true
    field :auth, :string, redact: true
  end
end

defmodule Redus.Conversation do
  use Ecto.Schema

  schema "conversations" do
    belongs_to :family, Redus.Family
    field :name, :string
    field :direct_key, :string
  end
end

defmodule Redus.Participant do
  use Ecto.Schema

  @primary_key false
  schema "participants" do
    belongs_to :family, Redus.Family, primary_key: true
    belongs_to :conversation, Redus.Conversation, primary_key: true
    belongs_to :member, Redus.Member, primary_key: true
    field :history_after_id, :integer, default: 0
    field :last_read_message_id, :integer, default: 0
    field :last_delivered_message_id, :integer, default: 0
    field :group_creator, :boolean, default: false
  end
end

defmodule Redus.Message do
  use Ecto.Schema

  schema "messages" do
    belongs_to :family, Redus.Family
    belongs_to :conversation, Redus.Conversation
    belongs_to :member, Redus.Member
    belongs_to :reply_to, Redus.Message
    field :body, :string
    timestamps(type: :utc_datetime)
  end
end

defmodule Redus.MemberAvatar do
  use Ecto.Schema

  @primary_key false
  schema "member_avatars" do
    belongs_to :member, Redus.Member, primary_key: true
    field :version, :string
    field :data, :binary, redact: true
  end
end

defmodule Redus.MessagePhoto do
  use Ecto.Schema

  @primary_key false
  schema "message_photos" do
    belongs_to :message, Redus.Message, primary_key: true
    field :width, :integer
    field :height, :integer
    field :data, :binary, redact: true
  end
end
