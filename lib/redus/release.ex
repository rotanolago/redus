defmodule Redus.Release do
  @moduledoc """
  Used for executing DB release tasks when run in production without Mix
  installed.
  """
  @app :redus

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    load_app()
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  def provision do
    slug = System.fetch_env!("FAMILY_SLUG")
    name = System.fetch_env!("FAMILY_NAME")
    email = System.fetch_env!("ADMIN_EMAIL")

    password =
      case IO.read(:stdio, :line) do
        line when is_binary(line) ->
          line |> String.trim_trailing("\n") |> String.trim_trailing("\r")

        _ ->
          raise "Provide the admin password on standard input"
      end

    load_app()

    case Ecto.Migrator.with_repo(Redus.Repo, fn _ ->
           Redus.Accounts.provision(slug, name, email, password)
         end) do
      {:ok, {:ok, :ok}, _} -> IO.puts("Family admin provisioned for #{slug}")
      {:ok, {:error, reason}, _} -> raise "Provisioning failed: #{reason}"
      {:error, reason} -> raise "Could not start the repository: #{inspect(reason)}"
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.ensure_all_started(:ssl)
    Application.ensure_loaded(@app)
  end
end
