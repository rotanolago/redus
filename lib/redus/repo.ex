defmodule Redus.Repo do
  use Ecto.Repo,
    otp_app: :redus,
    adapter: Ecto.Adapters.SQLite3

  def write_transaction(fun), do: transaction(fun, mode: :immediate)
end
