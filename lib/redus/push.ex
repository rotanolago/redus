defmodule Redus.Push do
  import Ecto.Query
  require Logger

  alias Redus.{Member, MemberToken, Message, Participant, PushPresence, PushSubscription, Repo}

  def public_key, do: Application.get_env(:web_push, :vapid, [])[:public_key]

  def enable(session_id, %{"endpoint" => endpoint, "keys" => %{"p256dh" => key, "auth" => auth}}) do
    with true <- valid_endpoint?(endpoint),
         true <- valid_key?(key),
         true <- is_binary(auth) and byte_size(auth) == 22,
         {:ok, <<_::128>>} <- Base.url_decode64(auth, padding: false) do
      Repo.write_transaction(fn ->
        unless Repo.exists?(
                 from(t in MemberToken,
                   where:
                     t.id == ^session_id and t.purpose == "session" and
                       t.expires_at > ^DateTime.utc_now(:second)
                 )
               ),
               do: Repo.rollback(:invalid)

        expired =
          from s in PushSubscription,
            where: s.member_token_id in subquery(expired_sessions())

        Repo.delete_all(expired, log: false)

        if Repo.exists?(
             from(s in PushSubscription,
               where: s.endpoint == ^endpoint and s.member_token_id != ^session_id
             ),
             log: false
           ),
           do: Repo.rollback(:invalid)

        Repo.insert!(
          %PushSubscription{
            member_token_id: session_id,
            endpoint: endpoint,
            p256dh: key,
            auth: auth
          },
          conflict_target: :member_token_id,
          on_conflict: {:replace, [:endpoint, :p256dh, :auth]},
          log: false
        )

        :ok
      end)
    else
      _ -> {:error, :invalid}
    end
  end

  def enable(_, _), do: {:error, :invalid}

  def enabled?(session_id, endpoint) when is_binary(endpoint) and byte_size(endpoint) <= 2048 do
    Repo.exists?(
      from(s in PushSubscription,
        where: s.member_token_id == ^session_id and s.endpoint == ^endpoint
      ),
      log: false
    )
  end

  def enabled?(_, _), do: false

  def disable(session_id) do
    Repo.delete_all(from(s in PushSubscription, where: s.member_token_id == ^session_id),
      log: false
    )

    :ok
  end

  def enqueue(%Message{id: id}) do
    if public_key() do
      Task.Supervisor.start_child(Redus.PushTasks, fn -> deliver(id) end)
    end

    :ok
  catch
    :exit, {:noproc, {GenServer, :call, [Redus.PushTasks | _]}} -> :ok
  end

  def deliver(message_id, transport \\ &send_notification/2) do
    eligible = eligible_subscriptions(message_id)

    subscription_ids = Repo.all(from(s in eligible, select: s.id), log: false)

    Enum.each(subscription_ids, &deliver_to_subscription(&1, eligible, transport))

    :ok
  end

  defp deliver_to_subscription(id, eligible, transport) do
    subscription_and_member =
      Repo.one(
        from([subscription, _token, member] in eligible,
          where: subscription.id == ^id,
          select: {subscription, member}
        ),
        log: false
      )

    case subscription_and_member do
      {%PushSubscription{} = subscription, %Member{} = member} ->
        cond do
          PushPresence.visible?(subscription.member_token_id) ->
            :ok

          not valid_endpoint?(subscription.endpoint) ->
            :ok

          true ->
            deliver_notification(subscription, member, transport)
        end

      nil ->
        :ok
    end
  end

  defp deliver_notification(subscription, member, transport) do
    unread_count =
      member
      |> Redus.Chat.conversations()
      |> Enum.map(& &1.unread_count)
      |> Enum.sum()

    if transport.(subscription, %{count: unread_count}) == :gone do
      Repo.delete_all(
        from(s in PushSubscription,
          where:
            s.id == ^subscription.id and s.endpoint == ^subscription.endpoint and
              s.member_token_id == ^subscription.member_token_id
        ),
        log: false
      )
    end
  end

  defp eligible_subscriptions(message_id) do
    from s in PushSubscription,
      join: t in assoc(s, :member_token),
      join: member in Member,
      on: member.id == t.member_id and member.status == "approved",
      join: p in Participant,
      on: p.member_id == member.id and p.family_id == member.family_id,
      join: m in Message,
      on:
        m.family_id == p.family_id and m.conversation_id == p.conversation_id and
          m.id > p.history_after_id and m.member_id != p.member_id,
      where:
        m.id == ^message_id and t.purpose == "session" and
          t.expires_at > ^DateTime.utc_now(:second)
  end

  defp expired_sessions do
    from t in MemberToken, where: t.expires_at <= ^DateTime.utc_now(:second), select: t.id
  end

  defp valid_endpoint?(endpoint) when is_binary(endpoint) and byte_size(endpoint) in 1..2048 do
    case URI.new(endpoint) do
      {:ok,
       %URI{
         scheme: "https",
         port: 443,
         userinfo: nil,
         query: nil,
         fragment: nil,
         host: host,
         path: path
       }}
      when is_binary(host) and is_binary(path) ->
        Regex.match?(~r/\A\/[A-Za-z0-9_\/.:=~-]+\z/, path) and
          not Enum.any?(String.split(path, "/"), &(&1 in [".", ".."])) and
          allowed_provider?(host, path)

      _ ->
        false
    end
  end

  defp valid_endpoint?(_), do: false

  defp allowed_provider?("fcm.googleapis.com", "/fcm/send/" <> token), do: token != ""

  defp allowed_provider?("updates.push.services.mozilla.com", "/wpush/v2/" <> token),
    do: token != ""

  defp allowed_provider?("web.push.apple.com", _path), do: true
  defp allowed_provider?(_, _), do: false

  defp valid_key?(key) when is_binary(key) and byte_size(key) == 87 do
    with {:ok, <<4, _::512>> = point} <- Base.url_decode64(key, padding: false) do
      is_binary(:crypto.compute_key(:ecdh, point, <<1::256>>, :prime256v1))
    else
      _ -> false
    end
  rescue
    ErlangError -> false
  end

  defp valid_key?(_), do: false

  defp send_notification(subscription, payload) do
    body =
      WebPush.Encryption.encrypt(JSON.encode!(payload), subscription.p256dh, subscription.auth)

    headers = [
      {"authorization", WebPush.Vapid.authorization_header(subscription.endpoint)},
      {"content-type", "application/octet-stream"},
      {"content-encoding", "aes128gcm"},
      {"ttl", "120"},
      {"topic", Base.url_encode64("redus", padding: false)}
    ]

    request = Finch.build(:post, subscription.endpoint, headers, body)

    case Finch.request(request, Redus.PushHTTP,
           pool_timeout: 2_000,
           receive_timeout: 4_000,
           request_timeout: 6_000
         ) do
      {:ok, %{status: status}} when status in 200..299 -> :ok
      {:ok, %{status: status}} when status in [404, 410] -> :gone
      {:ok, %{status: status}} -> Logger.warning("Redus push provider returned HTTP #{status}")
      {:error, _} -> Logger.warning("Redus push transport failed")
    end
  rescue
    _ -> Logger.warning("Redus could not send a push notification")
  end
end
