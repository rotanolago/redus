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
  end
end

defmodule Redus.Message do
  use Ecto.Schema

  schema "messages" do
    belongs_to :family, Redus.Family
    belongs_to :conversation, Redus.Conversation
    belongs_to :member, Redus.Member
    field :body, :string
    timestamps(type: :utc_datetime)
  end
end
