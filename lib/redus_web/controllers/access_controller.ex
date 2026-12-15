defmodule RedusWeb.AccessController do
  use RedusWeb, :controller

  alias Redus.{Accounts, Chat, RateLimit}

  def home(conn, _) do
    case Accounts.member_session_family(get_session(conn, :member_token)) do
      nil -> render_home(conn)
      slug -> redirect(conn, to: ~p"/f/#{slug}/chat")
    end
  end

  def home_login(conn, params), do: login(conn, params, :member, :home)

  def request_reset_form(conn, params) do
    render(conn, :request_reset, family_slug: family_input(params), submitted: false)
  end

  def request_reset(conn, params) do
    limited(conn, :request_reset, fn ->
      Accounts.request_reset(family_input(params), form_value(params["username"], 32))
      render(conn, :request_reset, family_slug: "", submitted: true)
    end)
  end

  def member_form(conn, _), do: form(conn, :member)
  def admin_form(conn, _), do: form(conn, :admin)
  def join_form(conn, _), do: form(conn, :join)
  def reset_form(conn, _), do: form(conn, :reset)

  def member_login(conn, params), do: login(conn, params, :member)
  def admin_login(conn, params), do: login(conn, params, :admin)

  defp login(conn, params, role, source \\ :family) do
    slug = if source == :home, do: family_input(params), else: slug(conn)

    username =
      if source == :home, do: form_value(params["username"], 32), else: params["username"]

    limited(conn, role, fn ->
      family = Accounts.family(slug)

      result =
        case role do
          :member -> Accounts.member_login(family, username, params["password"])
          :admin -> Accounts.admin_login(family, params["email"], params["password"])
        end

      case {role, result} do
        {:member, {:ok, token}} ->
          Accounts.logout_member(get_session(conn, :member_token))
          conn |> new_session(:member_token, token) |> redirect(to: ~p"/f/#{slug}/chat")

        {:admin, {:ok, token}} ->
          Accounts.logout_admin(get_session(conn, :admin_token))
          conn |> new_session(:admin_token, token) |> redirect(to: ~p"/f/#{slug}/admin")

        _ ->
          message =
            if role == :member,
              do:
                "Sign-in failed. Check your credentials or ask your family admin about approval.",
              else: "Sign-in failed. Check your email and password."

          conn = put_status(conn, :unauthorized)

          if source == :home,
            do: render_home(conn, slug, username, message),
            else: form(conn, role, message)
      end
    end)
  end

  def join(conn, params) do
    limited(conn, :join, fn ->
      Accounts.register(slug(conn), params["token"], params["username"], params["password"])

      form(
        conn,
        :join,
        "If your request was accepted, an admin will need to approve it before you can sign in."
      )
    end)
  end

  def reset(conn, params) do
    limited(conn, :reset, fn ->
      case Accounts.reset_password(slug(conn), params["token"], params["password"]) do
        {:ok, _} ->
          redirect(conn, to: ~p"/f/#{slug(conn)}/login")

        _ ->
          conn
          |> put_status(:unprocessable_entity)
          |> assign(:retry_token, retry_token(params["token"]))
          |> form(:reset, "Reset failed. Check the link and password requirements.")
      end
    end)
  end

  def member_logout(conn, _) do
    Accounts.logout_member(get_session(conn, :member_token))
    conn |> delete_session(:member_token) |> redirect(to: ~p"/f/#{slug(conn)}/login")
  end

  def admin_logout(conn, _) do
    Accounts.logout_admin(get_session(conn, :admin_token))
    conn |> delete_session(:admin_token) |> redirect(to: ~p"/f/#{slug(conn)}/admin/login")
  end

  def panel(conn, _) do
    with_admin(conn, fn admin -> render_panel(conn, admin) end)
  end

  def admin_action(conn, params) do
    with_admin(conn, fn admin ->
      slug = slug(conn)

      case {params["action"], positive_id(params["member_id"])} do
        {"rotate_invite", _} ->
          token = Accounts.rotate_invite(admin, :rotate)

          render_panel(
            conn,
            admin,
            absolute_url(~p"/f/#{slug}/join", token),
            "Signup link created."
          )

        {"revoke_invite", _} ->
          Accounts.rotate_invite(admin, :revoke)
          conn |> put_flash(:info, "Signup link revoked.") |> redirect(to: ~p"/f/#{slug}/admin")

        {"delete_group", _} ->
          with {:ok, id} <- positive_id(params["conversation_id"]),
               :ok <- Chat.delete_group(admin, id) do
            conn
            |> put_flash(:info, "Group and all its messages deleted.")
            |> redirect(to: ~p"/f/#{slug}/admin")
          else
            _ -> send_resp(conn, :not_found, "Group not available")
          end

        {"reset", {:ok, id}} ->
          case Accounts.issue_reset(admin, id) do
            {:ok, token} ->
              render_panel(
                conn,
                admin,
                absolute_url(~p"/f/#{slug}/reset", token),
                "Password reset link created."
              )

            _ ->
              send_resp(conn, :not_found, "Member not available")
          end

        {"dismiss_reset_request", {:ok, id}} ->
          case Accounts.dismiss_reset_request(admin, id) do
            :ok ->
              conn
              |> put_flash(:info, "Password reset request dismissed.")
              |> redirect(to: ~p"/f/#{slug}/admin")

            _ ->
              send_resp(conn, :not_found, "Request not available")
          end

        {status, {:ok, id}} when status in ["approved", "rejected", "suspended"] ->
          case Accounts.set_status(admin, id, status) do
            {:ok, _} -> redirect(conn, to: ~p"/f/#{slug}/admin")
            _ -> send_resp(conn, :not_found, "Member not available")
          end

        _ ->
          send_resp(conn, :bad_request, "Invalid action")
      end
    end)
  end

  defp with_admin(conn, fun) do
    case Accounts.admin_from_session(slug(conn), get_session(conn, :admin_token)) do
      nil -> redirect(conn, to: ~p"/f/#{slug(conn)}/admin/login")
      admin -> fun.(admin)
    end
  end

  defp render_panel(conn, admin, link \\ nil, notice \\ nil) do
    members = Accounts.list_members(admin)

    render(conn, :panel,
      slug: slug(conn),
      members: members,
      reset_requests: Enum.reject(members, &is_nil(&1.reset_requested_at)),
      groups: Chat.admin_groups(admin),
      link: link,
      notice: notice
    )
  end

  defp render_home(conn, family_slug \\ "", username \\ "", message \\ nil) do
    render(conn, :home, family_slug: family_slug, username: username, message: message)
  end

  defp family_input(params),
    do: params["family_slug"] |> form_value(40) |> String.downcase(:ascii)

  defp form_value(value, max_length) when is_binary(value) do
    value = String.trim(value)
    if byte_size(value) <= max_length and String.valid?(value), do: value, else: ""
  end

  defp form_value(_, _), do: ""

  defp form(conn, mode, message \\ nil) do
    render(conn, :access, mode: mode, slug: slug(conn), message: message)
  end

  defp limited(conn, action, callback) do
    if RateLimit.allow?(action, client_ip(conn)) do
      callback.()
    else
      conn
      |> put_resp_header("retry-after", "60")
      |> send_resp(429, "Too many attempts. Try again shortly.")
    end
  end

  defp client_ip(conn) do
    with true <- Application.get_env(:redus, :trust_proxy_client_ip, false),
         [header] <- get_req_header(conn, "x-redus-client-ip"),
         {:ok, ip} <- :inet.parse_address(String.to_charlist(header)) do
      ip
    else
      _ -> conn.remote_ip
    end
  end

  defp positive_id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> :error
    end
  end

  defp positive_id(_), do: :error

  defp slug(conn), do: conn.path_params["family_slug"]

  defp new_session(conn, key, token),
    do: conn |> configure_session(renew: true) |> put_session(key, token)

  defp absolute_url(path, token), do: RedusWeb.Endpoint.url() <> path <> "#" <> token

  defp retry_token(token) when is_binary(token) and byte_size(token) == 43, do: token
  defp retry_token(_), do: nil
end
