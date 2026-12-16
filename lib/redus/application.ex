defmodule Redus.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    if Application.get_env(:redus, :run_migrations_on_start, false) do
      Redus.Release.migrate()
    end

    children = [
      RedusWeb.Telemetry,
      Redus.Repo,
      {DNSCluster, query: Application.get_env(:redus, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Redus.PubSub},
      {Task.Supervisor, name: Redus.ImageTasks, max_children: 2},
      {Task.Supervisor, name: Redus.PushTasks, max_children: 4},
      {Finch,
       name: Redus.PushHTTP, pools: %{default: [conn_opts: [transport_opts: [timeout: 4_000]]]}},
      Redus.PushPresence,
      Redus.RateLimit,
      RedusWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Redus.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    RedusWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
