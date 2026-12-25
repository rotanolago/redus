defmodule RedusWeb.ChatLive do
  use RedusWeb, :live_view

  alias Redus.{Accounts, Avatars, Chat, Image}

  @pubsub Redus.PubSub

  @impl true
  def mount(%{"family_slug" => slug}, session, socket) do
    token = session["member_token"]

    socket =
      assign(socket,
        slug: slug,
        token: token,
        active: nil,
        messages: [],
        next: nil,
        replying_to: nil,
        offered_delivery_targets: MapSet.new(),
        adding_members: false,
        group_candidates: [],
        confirming_delete: false,
        editing_avatar: false,
        avatars: %{}
      )

    authorized(socket, fn socket ->
      member = socket.assigns.member

      if connected?(socket) do
        Phoenix.PubSub.subscribe(@pubsub, Accounts.member_topic(member.id))
        Phoenix.PubSub.subscribe(@pubsub, Accounts.session_topic(token))
        Phoenix.PubSub.subscribe(@pubsub, Chat.inbox_topic(member.family_id, member.id))
        Phoenix.PubSub.subscribe(@pubsub, Avatars.topic(member.family_id))
        Process.send_after(self(), :check_session, 60_000)
      end

      opts = [
        accept: Image.extensions(),
        max_entries: 1,
        max_file_size: Image.max_input_bytes(),
        auto_upload: true
      ]

      socket
      |> allow_upload(:avatar, opts)
      |> allow_upload(:photo, opts)
      |> refresh_inbox()
      |> refresh_avatars()
    end)
    |> then(&{:ok, &1})
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket =
      authorized(socket, fn socket ->
        socket =
          socket
          |> unsubscribe_chat()
          |> cancel_entries(:photo)
          |> assign(
            adding_members: false,
            group_candidates: [],
            confirming_delete: false,
            replying_to: nil
          )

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
       with {:ok, ids} <- participant_ids(params["participants"]),
            {:ok, chat} <- Chat.group(socket.assigns.member, params["name"], ids) do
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

  def handle_event("toggle_add_members", _, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       case socket.assigns.active do
         %{group?: true} ->
           socket
           |> assign(:adding_members, not socket.assigns.adding_members)
           |> refresh_group_candidates()

         _ ->
           socket
       end
     end)}
  end

  def handle_event("add_group_member", params, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with %{id: group_id, group?: true} <- socket.assigns.active,
            {:ok, member_id} <- id(params["member_id"]),
            {:ok, _} <- Chat.add_group_member(socket.assigns.member, group_id, member_id) do
         socket
         |> assign(adding_members: false, group_candidates: [])
         |> put_flash(:info, "Member added to the group.")
       else
         {:error, :full} ->
           put_flash(socket, :error, "This group has reached its 50-member limit.")

         _ ->
           socket
           |> refresh_group_candidates()
           |> put_flash(:error, "That member can't be added to this group.")
       end
     end)}
  end

  def handle_event("cancel_add_members", _, socket) do
    {:noreply, assign(socket, adding_members: false, group_candidates: [])}
  end

  def handle_event("confirm_delete", _, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       case socket.assigns.active do
         %{deletable?: true} -> assign(socket, :confirming_delete, true)
         _ -> socket
       end
     end)}
  end

  def handle_event("cancel_delete", _, socket) do
    {:noreply, assign(socket, :confirming_delete, false)}
  end

  def handle_event("delete_conversation", _, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with true <- socket.assigns.confirming_delete,
            %{id: id, deletable?: true} <- socket.assigns.active,
            :ok <- Chat.delete_conversation(socket.assigns.member, id) do
         socket
         |> refresh_inbox()
         |> put_flash(:info, "Conversation and all its messages deleted.")
         |> push_patch(to: ~p"/f/#{socket.assigns.slug}/chat")
       else
         _ ->
           socket
           |> assign(:confirming_delete, false)
           |> put_flash(:error, "This conversation could not be deleted.")
       end
     end)}
  end

  def handle_event("validate_upload", _, socket), do: {:noreply, socket}

  def handle_event("cancel_image", %{"kind" => kind, "ref" => ref}, socket)
      when kind in ["avatar", "photo"] do
    upload = if kind == "avatar", do: :avatar, else: :photo
    {:noreply, cancel_upload(socket, upload, ref)}
  end

  def handle_event("toggle_avatar", _, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       if socket.assigns.editing_avatar do
         socket |> cancel_entries(:avatar) |> assign(:editing_avatar, false)
       else
         assign(socket, :editing_avatar, true)
       end
     end)}
  end

  def handle_event("save_avatar", _, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       case staged_image(socket, :avatar) do
         {:ok, %Image{} = image} ->
           # Image normalization can take time; recheck the session before writing.
           authorized(socket, fn socket ->
             case Avatars.replace(socket.assigns.member, image) do
               :ok -> socket |> refresh_avatars() |> put_flash(:info, "Avatar updated.")
               _ -> image_error(socket, :unavailable)
             end
           end)

         {:ok, nil} ->
           put_flash(socket, :error, "Choose an image for your avatar.")

         {:error, reason} ->
           image_error(socket, reason)
       end
     end)}
  end

  def handle_event("remove_avatar", _, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       case Avatars.remove(socket.assigns.member) do
         :ok ->
           socket
           |> cancel_entries(:avatar)
           |> refresh_avatars()
           |> put_flash(:info, "Avatar removed.")

         _ ->
           image_error(socket, :unavailable)
       end
     end)}
  end

  def handle_event("reply", params, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with %{id: conversation_id} <- socket.assigns.active,
            {:ok, message_id} <- id(params["message_id"]),
            target when not is_nil(target) <-
              Chat.reply_target(socket.assigns.member, conversation_id, message_id) do
         socket |> assign(replying_to: target) |> push_event("reply-selected", %{})
       else
         _ -> put_flash(socket, :error, "That message is not available.")
       end
     end)}
  end

  def handle_event("cancel_reply", _, socket), do: {:noreply, assign(socket, replying_to: nil)}

  def handle_event("send", params, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with %{id: id} <- socket.assigns.active,
            {:ok, image} <- staged_image(socket, :photo) do
         body = params["body"] || ""

         # Image normalization can take time; recheck the session before writing.
         authorized(socket, fn socket ->
           member = socket.assigns.member
           reply_to_id = if socket.assigns.replying_to, do: socket.assigns.replying_to.id

           result =
             if image,
               do: Chat.send_photo(member, id, body, image, reply_to_id),
               else: Chat.send_message(member, id, body, reply_to_id)

           case result do
             {:ok, _} ->
               socket |> assign(replying_to: nil) |> push_event("message-sent", %{body: body})

             {:error, :not_found} ->
               unavailable(socket)

             {:error, :invalid_reply} ->
               put_flash(socket, :error, "That message is no longer available to reply to.")

             _ ->
               put_flash(
                 socket,
                 :error,
                 "Enter a message or attach a photo. Text is limited to 8,000 bytes."
               )
           end
         end)
       else
         {:error, reason} -> image_error(socket, reason)
         _ -> unavailable(socket)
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

  def handle_event("mark_read", params, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       with %{id: active_id} <- socket.assigns.active,
            {:ok, ^active_id} <- id(params["conversation_id"]),
            {:ok, message_id} <- id(params["message_id"]),
            true <- Enum.any?(socket.assigns.messages, &(&1.id == message_id)),
            :updated <- Chat.mark_read(socket.assigns.member, active_id, message_id) do
         refresh_chats(socket)
       else
         _ -> socket
       end
     end)}
  end

  def handle_event("delivery_sync", _, socket) do
    {:noreply, authorized(socket, &push_delivery_targets/1)}
  end

  def handle_event("mark_delivered", params, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       case params["targets"] do
         targets when is_list(targets) ->
           Enum.reduce(targets, socket, &mark_delivery_target/2)

         _ ->
           socket
       end
     end)}
  end

  @impl true
  def handle_info(:inbox_updated, socket) do
    {:noreply,
     authorized(socket, fn socket ->
       socket = refresh_inbox(socket)

       case socket.assigns.active do
         %{id: id} ->
           if Enum.any?(socket.assigns.chats, &(&1.id == id)) do
             socket
           else
             socket
             |> put_flash(:info, "This conversation was deleted.")
             |> push_patch(to: ~p"/f/#{socket.assigns.slug}/chat")
           end

         nil ->
           socket
       end
     end)}
  end

  def handle_info(:chat_updated, socket), do: {:noreply, authorized(socket, &refresh_chat/1)}

  def handle_info(:unread_updated, socket), do: {:noreply, authorized(socket, &refresh_chats/1)}

  def handle_info(:receipts_updated, socket),
    do: {:noreply, authorized(socket, &refresh_receipts/1)}

  def handle_info(:avatars_updated, socket),
    do: {:noreply, authorized(socket, &refresh_avatars/1)}

  def handle_info(:group_members_updated, socket),
    do: {:noreply, authorized(socket, &refresh_group_candidates/1)}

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
    socket |> refresh_chats() |> assign(:people, Chat.people(socket.assigns.member))
  end

  defp refresh_chats(socket) do
    chats = Chat.conversations(socket.assigns.member)
    count = Enum.sum(Enum.map(chats, & &1.unread_count))

    socket
    |> assign(:chats, chats)
    |> push_event("app-badge", %{count: count})
    |> push_delivery_targets()
  end

  defp push_delivery_targets(socket) do
    if connected?(socket) do
      targets = Chat.delivery_targets(socket.assigns.member)

      offered =
        targets
        |> Enum.map(&delivery_target/1)
        |> Enum.reduce(MapSet.new(), fn
          {:ok, target}, acc -> MapSet.put(acc, target)
          _, acc -> acc
        end)

      socket
      |> assign(:offered_delivery_targets, offered)
      |> push_event("delivery-targets", %{targets: targets})
    else
      socket
    end
  end

  defp mark_delivery_target(target, socket) do
    # Only acknowledge exact targets offered to this connected LiveView.
    with {:ok, {conversation_id, message_id} = key} <- delivery_target(target),
         true <- MapSet.member?(socket.assigns.offered_delivery_targets, key),
         result when result in [:updated, :unchanged] <-
           Chat.mark_delivered(socket.assigns.member, conversation_id, message_id) do
      assign(
        socket,
        :offered_delivery_targets,
        MapSet.delete(socket.assigns.offered_delivery_targets, key)
      )
    else
      _ -> socket
    end
  end

  defp delivery_target(
         %{"conversation_id" => conversation_id, "message_id" => message_id} = target
       )
       when map_size(target) == 2 do
    receipt_target(conversation_id, message_id)
  end

  defp delivery_target(%{conversation_id: conversation_id, message_id: message_id} = target)
       when map_size(target) == 2 do
    receipt_target(conversation_id, message_id)
  end

  defp delivery_target(_), do: :error

  defp receipt_target(conversation_id, message_id) do
    with {:ok, conversation_id} <- receipt_id(conversation_id),
         {:ok, message_id} <- receipt_id(message_id) do
      {:ok, {conversation_id, message_id}}
    end
  end

  defp receipt_id(value) when is_integer(value) and value in 1..9_223_372_036_854_775_807,
    do: {:ok, value}

  defp receipt_id(value), do: id(value)

  defp refresh_avatars(socket),
    do: assign(socket, :avatars, Avatars.versions(socket.assigns.member))

  defp cancel_entries(socket, kind) do
    Enum.reduce(socket.assigns.uploads[kind].entries, socket, &cancel_upload(&2, kind, &1.ref))
  end

  defp staged_image(socket, kind) do
    upload = socket.assigns.uploads[kind]

    cond do
      upload_errors(upload) != [] or Enum.any?(upload.entries, &(upload_errors(upload, &1) != [])) ->
        {:error, :invalid_image}

      true ->
        case uploaded_entries(socket, kind) do
          {[], []} ->
            {:ok, nil}

          {[_], []} ->
            [result] =
              consume_uploaded_entries(socket, kind, fn %{path: path}, entry ->
                case Image.normalize(path, entry.client_name, kind) do
                  {:error, :busy} = error -> {:postpone, error}
                  result -> {:ok, result}
                end
              end)

            result

          _ ->
            {:error, :uploading}
        end
    end
  end

  defp image_error(socket, reason) do
    message =
      case reason do
        :uploading -> "Wait for the image to finish uploading."
        :busy -> "The server is processing other images. Try again shortly."
        :unavailable -> "Image processing is unavailable."
        _ -> "Could not use that image. Choose a valid JPEG, PNG, WebP or HEIC up to 10 MB."
      end

    put_flash(socket, :error, message)
  end

  attr :reply, :map, required: true
  attr :slug, :string, required: true

  defp reply_quote(assigns) do
    ~H"""
    <div data-reply-quote class="flex min-w-0 items-center gap-2 rounded-lg bg-black/10 p-2 text-sm">
      <div :if={@reply.unavailable} class="min-w-0 italic opacity-75">
        Original message unavailable
      </div>
      <div :if={!@reply.unavailable} class="min-w-0 flex-1">
        <p class="truncate font-semibold">{@reply.author}</p>
        <p :if={@reply.body != ""} class="quote-body">{quote_excerpt(@reply.body)}</p>
        <p :if={@reply.photo_width && @reply.body == ""} class="opacity-75">Photo</p>
      </div>
      <img
        :if={!@reply.unavailable && @reply.photo_width}
        src={~p"/f/#{@slug}/media/photos/#{@reply.id}"}
        alt="Quoted photo"
        loading="lazy"
        class="size-10 shrink-0 rounded object-cover"
      />
    </div>
    """
  end

  defp quote_excerpt(body) do
    if String.length(body) > 100, do: String.slice(body, 0, 100) <> "…", else: body
  end

  attr :message, :map, required: true
  attr :slug, :string, required: true

  defp message_content(assigns) do
    ~H"""
    <img
      :if={@message.photo_width}
      src={~p"/f/#{@slug}/media/photos/#{@message.id}"}
      width={@message.photo_width}
      height={@message.photo_height}
      alt={"Photo from #{@message.author}"}
      loading="lazy"
      class="h-auto max-h-96 max-w-full rounded-box object-contain"
    />
    <p :if={@message.body != ""} class="whitespace-pre-wrap">{@message.body}</p>
    """
  end

  defp reply_photo_width(reply) do
    min(reply.photo_width, div(reply.photo_width * 384, reply.photo_height))
  end

  attr :upload, :map, required: true
  attr :label, :string, required: true
  attr :compact, :boolean, default: false

  defp image_picker(assigns) do
    ~H"""
    <div id={"#{@upload.name}-picker"} class={@compact && "shrink-0"}>
      <.live_file_input upload={@upload} class="peer sr-only" />
      <label
        for={@upload.ref}
        title={@label}
        class={[
          "btn btn-success rounded-full shadow-sm transition-colors hover:brightness-95 peer-focus-visible:outline peer-focus-visible:outline-2 peer-focus-visible:outline-offset-2 peer-focus-visible:outline-success",
          if(@compact, do: "btn-circle size-11", else: "btn-sm w-fit")
        ]}
      >
        <svg
          aria-hidden="true"
          class={if @compact, do: "size-5", else: "size-4"}
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="2"
          stroke-linecap="round"
          stroke-linejoin="round"
        >
          <rect x="3" y="3" width="18" height="18" rx="3" />
          <circle cx="8.5" cy="8.5" r="1.5" />
          <path d="m21 15-4-4L5 21" />
        </svg>
        <span class={@compact && "sr-only"}>{@label}</span>
      </label>
      <.image_upload_feedback :if={!@compact} upload={@upload} />
    </div>
    """
  end

  attr :upload, :map, required: true

  defp image_upload_feedback(assigns) do
    ~H"""
    <div :if={upload_errors(@upload) != [] or @upload.entries != []} class="space-y-2">
      <p :for={error <- upload_errors(@upload)} class="text-sm text-error" role="alert">
        {upload_error(error)}
      </p>
      <div :for={entry <- @upload.entries} class="flex flex-wrap items-center gap-2">
        <.live_img_preview
          :if={String.downcase(Path.extname(entry.client_name)) not in [".heic", ".heif"]}
          entry={entry}
          class="size-12 rounded object-contain"
          alt="Selected image preview"
        />
        <span class="max-w-48 truncate text-sm">{entry.client_name}</span>
        <progress
          class="progress w-24"
          value={entry.progress}
          max="100"
          aria-label="Image upload progress"
        ></progress>
        <button
          type="button"
          class="btn btn-ghost btn-sm"
          phx-click="cancel_image"
          phx-value-kind={@upload.name}
          phx-value-ref={entry.ref}
        >
          Remove selection
        </button>
        <p :for={error <- upload_errors(@upload, entry)} class="text-sm text-error" role="alert">
          {upload_error(error)}
        </p>
      </div>
    </div>
    """
  end

  attr :status, :string, required: true

  defp receipt_indicator(assigns) do
    ~H"""
    <span
      data-receipt-status={@status}
      aria-label={receipt_label(@status)}
      role="img"
      class={[
        "inline-flex shrink-0 items-center",
        if(@status == "read",
          do: "text-orange-600 dark:text-orange-400",
          else: "text-base-content/60"
        )
      ]}
    >
      <svg
        data-receipt-icon
        aria-hidden="true"
        class="size-4"
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        stroke-width="2"
        stroke-linecap="round"
        stroke-linejoin="round"
      >
        <path class={if @status == "sent", do: "hidden"} d="m3 12 4 4 9-9" />
        <path class={if @status == "sent", do: "hidden"} d="m11 16 2 2 8-11" />
        <path class={if @status == "sent", do: nil, else: "hidden"} d="m5 12 4 4L19 6" />
      </svg>
    </span>
    """
  end

  defp receipt_label("sent"), do: "Sent"
  defp receipt_label("received"), do: "Received"
  defp receipt_label("read"), do: "Read"

  defp upload_error(:too_large), do: "Images cannot exceed 10 MB."
  defp upload_error(:too_many_files), do: "Choose only one image."
  defp upload_error(_), do: "Choose a JPEG, PNG, WebP or HEIC image."

  attr :chat, :map, required: true
  attr :versions, :map, required: true
  attr :slug, :string, required: true

  defp conversation_avatar(assigns) do
    ~H"""
    <span
      :if={@chat.group?}
      data-avatar-kind="group"
      class="inline-flex size-7 shrink-0 items-center justify-center rounded-full bg-base-300"
      aria-hidden="true"
    >
      <svg
        class="size-5"
        viewBox="0 0 24 24"
        fill="none"
        stroke="currentColor"
        stroke-width="2"
        stroke-linecap="round"
        stroke-linejoin="round"
      >
        <path d="M16 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2" />
        <circle cx="10" cy="7" r="4" />
        <path d="M20 21v-2a4 4 0 0 0-3-3.87M16 3.13a4 4 0 0 1 0 7.75" />
      </svg>
    </span>
    <span :if={!@chat.group?} data-avatar-kind="member">
      <.member_avatar name={@chat.title} member_id={@chat.peer_id} versions={@versions} slug={@slug} />
    </span>
    """
  end

  attr :name, :string, required: true
  attr :member_id, :integer, required: true
  attr :versions, :map, required: true
  attr :slug, :string, required: true
  attr :size, :string, default: "size-7"
  attr :initials, :boolean, default: false

  defp member_avatar(assigns) do
    ~H"""
    <span
      class={[
        "inline-flex shrink-0 items-center justify-center overflow-hidden rounded-full bg-base-300 align-middle text-xs font-semibold",
        @size
      ]}
      aria-hidden="true"
    >
      <img
        :if={version = @versions[@member_id]}
        src={~p"/f/#{@slug}/media/avatars/#{@member_id}/#{version}"}
        alt=""
        loading="lazy"
        class="size-full object-cover"
      />
      <span :if={!@versions[@member_id]}>
        {if @initials, do: member_initials(@name), else: @name |> String.first() |> String.upcase()}
      </span>
    </span>
    """
  end

  defp member_initials(name) do
    case String.split(name, "_", trim: true) do
      [] -> String.first(name)
      parts -> parts |> Enum.take(2) |> Enum.map_join(&String.first/1)
    end
    |> String.upcase()
  end

  defp refresh_group_candidates(%{assigns: %{adding_members: true, active: %{id: id}}} = socket) do
    assign(socket, :group_candidates, Chat.group_candidates(socket.assigns.member, id))
  end

  defp refresh_group_candidates(socket), do: assign(socket, :group_candidates, [])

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

  defp refresh_receipts(%{assigns: %{active: nil}} = socket), do: socket

  defp refresh_receipts(socket) do
    assign(socket, :messages, Chat.with_receipts(socket.assigns.member, socket.assigns.messages))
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

  defp participant_ids(values) when is_list(values) and length(values) <= 49 do
    ids = Enum.map(values, &id/1)

    if Enum.all?(ids, &match?({:ok, _}, &1)) do
      {:ok, for({:ok, member_id} <- ids, do: member_id)}
    else
      :error
    end
  end

  defp participant_ids(_), do: :error

  defp id(value) when is_binary(value) and byte_size(value) <= 19 do
    case Integer.parse(value) do
      {id, ""} when id in 1..9_223_372_036_854_775_807 -> {:ok, id}
      _ -> :error
    end
  end

  defp id(_), do: :error
end
