defmodule RedusWeb.ChatLive do
  use RedusWeb, :live_view

  alias Redus.{Accounts, Chat}

  @pubsub Redus.PubSub

  @impl true
  def mount(%{"family_slug" => slug}, session, socket) do
    token = session["member_token"]
    socket = assign(socket, slug: slug, token: token, active: nil, messages: [], next: nil)

    authorized(socket, fn socket ->
      member = socket.assigns.member

      if connected?(socket) do
        Phoenix.PubSub.subscribe(@pubsub, Accounts.member_topic(member.id))
        Phoenix.PubSub.subscribe(@pubsub, Accounts.session_topic(token))
        Phoenix.PubSub.subscribe(@pubsub, Chat.inbox_topic(member.family_id, member.id))
        Process.send_after(self(), :check_session, 60_000)
      end

      refresh_inbox(socket)
    end)
    |> then(&{:ok, &1})
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      authorized(socket, fn socket ->
        socket = unsubscribe_chat(socket)

        case socket.assigns.live_action do
          :index ->
            assign(socket, active: nil, messages: [], next: nil)

          :show ->
            with {:ok, id} <- id(params["conversation_id"]),
                 %{id: ^id} = conversation <-
                   Enum.find(Chat.conversations(socket.assigns.member), &(&1.id == id)) do
              socket = assign(socket, active: conversation)

              if connected?(socket) do
                Phoenix.PubSub.subscribe(@pubsub, Chat.topic(socket.assigns.member.family_id, id))
              end

              load_history(socket)
            else
              _ -> unavailable(socket)
            end
        end
      end)

    {:noreply, socket}
  end

  @impl true
  def handle_event("direct", params, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with {:ok, other} <- id(params["other"]),
            {:ok, chat} <- Chat.direct(socket.assigns.member, other) do
         open(socket, chat.id)
       else
         _ -> put_flash(socket, :error, "That member is not available.")
       end
     end)}
  end

  def handle_event("group", params, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with values when is_list(values) and length(values) <= 49 <- params["participants"],
            ids = Enum.map(values, &id/1),
            true <- Enum.all?(ids, &match?({:ok, _}, &1)),
            {:ok, chat} <-
              Chat.group(socket.assigns.member, params["name"], Enum.map(ids, &elem(&1, 1))) do
         open(socket, chat.id)
       else
         _ ->
           put_flash(
             socket,
             :error,
             "Enter a group name and select one to 49 available family members."
           )
       end
     end)}
  end

  def handle_event("send", params, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with %{id: id} <- socket.assigns.active,
            {:ok, _} <- Chat.send_message(socket.assigns.member, id, params["body"]) do
         push_event(socket, "message-sent", %{body: params["body"]})
       else
         _ ->
           put_flash(
             socket,
             :error,
             "Could not send. Messages must be nonempty and at most 8,000 bytes."
           )
       end
     end)}
  end

  def handle_event("older", _, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with %{id: id} <- socket.assigns.active,
            cursor when is_integer(cursor) <- socket.assigns.next do
         case Chat.history(socket.assigns.member, id, cursor) do
           {:ok, page, next} ->
             assign(socket, messages: page ++ socket.assigns.messages, next: next)

           _ ->
             unavailable(socket)
         end
       else
         _ -> socket
       end
     end)}
  end

  @impl true
  def handle_info(:inbox_updated, socket), do: {:noreply, authorized(socket, &refresh_inbox/1)}
  def handle_info(:chat_updated, socket), do: {:noreply, authorized(socket, &refresh_chat/1)}
  def handle_info(:session_revoked, socket), do: {:noreply, authorized(socket, & &1)}

  def handle_info(:check_session, socket) do
    Process.send_after(self(), :check_session, 60_000)
    {:noreply, authorized(socket, & &1)}
  end

  defp authorized(socket, callback) do
    case Accounts.member_from_session(socket.assigns.slug, socket.assigns.token) do
      nil -> redirect(socket, to: ~p"/f/#{socket.assigns.slug}/login")
      member -> callback.(assign(socket, member: member))
    end
  end

  defp refresh_inbox(socket) do
    member = socket.assigns.member
    assign(socket, chats: Chat.conversations(member), people: Chat.people(member))
  end

  defp unsubscribe_chat(socket) do
    if connected?(socket) and socket.assigns.active do
      Phoenix.PubSub.unsubscribe(
        @pubsub,
        Chat.topic(socket.assigns.member.family_id, socket.assigns.active.id)
      )
    end

    socket
  end

  defp load_history(socket) do
    case Chat.history(socket.assigns.member, socket.assigns.active.id) do
      {:ok, page, next} -> assign(socket, messages: page, next: next)
      _ -> unavailable(socket)
    end
  end

  defp refresh_chat(%{assigns: %{active: nil}} = socket), do: socket

  defp refresh_chat(socket) do
    case Chat.history(socket.assigns.member, socket.assigns.active.id) do
      {:ok, page, next} ->
        first = List.first(page)

        if first && Enum.any?(socket.assigns.messages, &(&1.id == first.id)) do
          older = Enum.take_while(socket.assigns.messages, &(&1.id < first.id))

          assign(socket,
            messages: older ++ page,
            next: if(older == [], do: next, else: socket.assigns.next)
          )
        else
          assign(socket, messages: page, next: next)
        end

      _ ->
        unavailable(socket)
    end
  end

  defp unavailable(socket) do
    socket
    |> put_flash(:error, "Conversation not available.")
    |> redirect(to: ~p"/f/#{socket.assigns.slug}/chat")
  end

  defp open(socket, id) do
    socket |> refresh_inbox() |> push_patch(to: ~p"/f/#{socket.assigns.slug}/chat/#{id}")
  end

  defp id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> :error
    end
  end

  defp id(_), do: :error
end
