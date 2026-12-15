defmodule RedusWeb.PWAController do
  use RedusWeb, :controller

  alias Redus.{Accounts, Push, PushPresence, RateLimit}

  def worker(conn, _) do
    conn
    |> put_resp_header("cache-control", "no-cache")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_content_type("text/javascript")
    |> send_file(200, Application.app_dir(:redus, "priv/static/sw.js"))
  end

  def push(conn, %{"family_slug" => slug, "action" => action} = params)
      when action in ~w(status enable disable presence) do
    with id when is_integer(id) <-
           Accounts.member_session_id(slug, get_session(conn, :member_token)),
         true <- RateLimit.allow?({:push, action}, id) do
      if action == "disable" or is_binary(Push.public_key()),
        do: handle_push(conn, action, id, params),
        else: send_resp(conn, :service_unavailable, "")
    else
      nil -> send_resp(conn, :not_found, "")
      false -> send_resp(conn, :too_many_requests, "")
    end
  end

  def push(conn, _), do: send_resp(conn, :bad_request, "")

  defp handle_push(conn, "status", id, params),
    do: json(conn, %{enabled: Push.enabled?(id, params["endpoint"])})

  defp handle_push(conn, "enable", id, params) do
    case Push.enable(id, params["subscription"]) do
      {:ok, :ok} -> json(conn, %{enabled: true})
      _ -> send_resp(conn, :unprocessable_entity, "")
    end
  end

  defp handle_push(conn, "disable", id, _) do
    :ok = Push.disable(id)
    json(conn, %{enabled: false})
  end

  defp handle_push(
         conn,
         "presence",
         id,
         %{"tab" => tab, "sequence" => sequence, "visible" => visible} = params
       )
       when is_binary(tab) and byte_size(tab) == 36 and is_boolean(visible) and
              is_integer(sequence) and sequence in 1..9_007_199_254_740_991 do
    if Push.enabled?(id, params["endpoint"]) do
      :ok = PushPresence.update(id, tab, sequence, visible)
    end

    send_resp(conn, :no_content, "")
  end

  defp handle_push(conn, _, _, _), do: send_resp(conn, :bad_request, "")
end
