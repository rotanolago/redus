defmodule Redus.Chat do
  import Ecto.Query

  alias Redus.{Admin, Conversation, Image, Member, Message, MessagePhoto, Participant, Repo}

  @page_size 30
  @group_limit 50

  def people(%Member{} = member), do: Repo.all(people_query(member))

  def conversations(%Member{id: me} = member) do
    unread_count =
      from m in Message,
        where:
          m.family_id == parent_as(:conversation).family_id and
            m.conversation_id == parent_as(:conversation).id,
        where:
          m.id >
            fragment(
              "max(?, ?)",
              parent_as(:participant).history_after_id,
              parent_as(:participant).last_read_message_id
            ),
        where: m.member_id != ^me,
        select: count()

    Repo.all(
      from [c, p] in accessible(member),
        left_join: other in Participant,
        on:
          not is_nil(c.direct_key) and other.family_id == c.family_id and
            other.conversation_id == c.id and other.member_id != ^me,
        left_join: person in Member,
        on: person.family_id == other.family_id and person.id == other.member_id,
        order_by: [desc: c.id],
        select: %{
          id: c.id,
          title: coalesce(c.name, person.username),
          peer_id: person.id,
          group?: is_nil(c.direct_key),
          deletable?: not is_nil(c.direct_key) or p.group_creator,
          unread_count: subquery(unread_count)
        }
    )
  end

  def direct(%Member{id: me} = member, other) when is_integer(other) and me != other do
    [a, b] = ids = Enum.sort([me, other])
    create(member, ids, %{direct_key: "#{a}:#{b}"})
  end

  def direct(_member, _other), do: {:error, :invalid}

  def group(%Member{id: me} = member, name, others) when is_binary(name) and is_list(others) do
    name = String.trim(name)

    if byte_size(name) in 1..100 and not String.contains?(name, <<0>>) and
         length(others) in 1..(@group_limit - 1) and Enum.all?(others, &is_integer/1) and
         me not in others do
      create(member, Enum.sort(Enum.uniq([me | others])), %{name: name})
    else
      {:error, :invalid}
    end
  end

  def group(_member, _name, _others), do: {:error, :invalid}

  def group_candidates(%Member{family_id: family} = member, id) do
    group = accessible_group(member, id)
    participants = from p in participants(family, id), select: p.member_id

    Repo.all(
      from m in people_query(member),
        where: exists(subquery(group)) and m.id not in subquery(participants)
    )
  end

  def add_group_member(%Member{family_id: family} = member, id, new_id)
      when is_integer(id) and is_integer(new_id) do
    result =
      Repo.write_transaction(fn ->
        participants = participants(family, id)

        with true <- Repo.exists?(accessible_group(member, id)),
             true <- Repo.exists?(from m in people_query(member), where: m.id == ^new_id),
             false <- Repo.exists?(from p in participants, where: p.member_id == ^new_id) do
          if Repo.aggregate(participants, :count) >= @group_limit, do: Repo.rollback(:full)

          # Chat writes and membership changes share the same SQLite write lock.
          last_id =
            from(m in Message, where: m.family_id == ^family and m.conversation_id == ^id)
            |> Repo.aggregate(:max, :id)

          Repo.insert!(%Participant{
            family_id: family,
            conversation_id: id,
            member_id: new_id,
            history_after_id: last_id || 0
          })
        else
          _ -> Repo.rollback(:invalid)
        end
      end)

    if match?({:ok, _}, result) do
      Phoenix.PubSub.broadcast(Redus.PubSub, inbox_topic(family, new_id), :inbox_updated)
      Phoenix.PubSub.broadcast(Redus.PubSub, topic(family, id), :group_members_updated)
    end

    result
  end

  def add_group_member(_member, _id, _new_id), do: {:error, :invalid}

  def admin_groups(%Admin{family_id: family}) do
    Repo.all(
      from c in family_groups(family),
        order_by: [asc: c.name, asc: c.id],
        select: %{id: c.id, name: c.name}
    )
  end

  def delete_group(%Admin{family_id: family}, id) when is_integer(id) do
    delete_authorized(family, id, from(c in family_groups(family), where: c.id == ^id))
  end

  def delete_conversation(%Member{family_id: family} = member, id) when is_integer(id) do
    authorized =
      from [c, p] in accessible(member),
        where: c.id == ^id and (not is_nil(c.direct_key) or p.group_creator)

    delete_authorized(family, id, authorized)
  end

  def history(%Member{} = member, id, before_id \\ nil) do
    if Repo.exists?(from [c, _] in accessible(member), where: c.id == ^id) do
      query =
        from [c, p, _, m] in readable_messages(member),
          join: author in assoc(m, :member),
          left_join: photo in MessagePhoto,
          on: photo.message_id == m.id,
          left_join: original in Message,
          on:
            original.id == m.reply_to_id and original.family_id == c.family_id and
              original.conversation_id == c.id and original.id > p.history_after_id,
          left_join: original_author in Member,
          on:
            original_author.id == original.member_id and original_author.family_id == c.family_id,
          left_join: original_photo in MessagePhoto,
          on: original_photo.message_id == original.id,
          where: c.id == ^id,
          order_by: [desc: m.id],
          limit: ^(@page_size + 1),
          select: %{
            id: m.id,
            member_id: m.member_id,
            author: author.username,
            body: m.body,
            at: m.inserted_at,
            photo_width: photo.width,
            photo_height: photo.height,
            reply_to_id: m.reply_to_id,
            original_id: original.id,
            original_author: original_author.username,
            original_body: original.body,
            original_photo_width: original_photo.width,
            original_photo_height: original_photo.height
          }

      query = if before_id, do: where(query, [_, _, _, m], m.id < ^before_id), else: query
      {page, remaining} = query |> Repo.all() |> Enum.split(@page_size)
      next = if remaining != [], do: List.last(page).id

      {:ok,
       page |> Enum.reverse() |> Enum.map(&reply_preview/1) |> then(&with_receipts(member, &1)),
       next}
    else
      {:error, :not_found}
    end
  end

  defp reply_preview(message) do
    reply =
      cond do
        is_nil(message.reply_to_id) ->
          nil

        is_nil(message.original_id) ->
          %{unavailable: true}

        true ->
          %{
            id: message.original_id,
            author: message.original_author,
            body: message.original_body,
            photo_width: message.original_photo_width,
            photo_height: message.original_photo_height,
            unavailable: false
          }
      end

    message
    |> Map.drop([
      :reply_to_id,
      :original_id,
      :original_author,
      :original_body,
      :original_photo_width,
      :original_photo_height
    ])
    |> Map.put(:reply, reply)
  end

  def reply_target(%Member{} = member, conversation_id, message_id)
      when is_integer(conversation_id) and is_integer(message_id) do
    Repo.one(
      from [c, _, _, m] in readable_messages(member),
        join: author in Member,
        on: author.id == m.member_id and author.family_id == c.family_id,
        left_join: photo in MessagePhoto,
        on: photo.message_id == m.id,
        where: c.id == ^conversation_id and m.id == ^message_id,
        select: %{
          id: m.id,
          author: author.username,
          body: m.body,
          photo_width: photo.width,
          photo_height: photo.height,
          unavailable: false
        }
    )
  end

  def reply_target(_, _, _), do: nil

  def delivery_targets(%Member{} = member) do
    me = member.id

    Repo.all(
      from [c, p] in accessible(member),
        join: m in Message,
        on: m.family_id == c.family_id and m.conversation_id == c.id,
        where: m.member_id != ^me and m.id > p.history_after_id,
        where:
          m.id >
            fragment(
              "max(?, ?)",
              p.last_delivered_message_id,
              p.last_read_message_id
            ),
        group_by: c.id,
        order_by: [asc: c.id],
        select: %{conversation_id: c.id, message_id: max(m.id)}
    )
  end

  def with_receipts(%Member{} = member, messages) when is_list(messages) do
    me = member.id

    ids =
      messages
      |> Enum.filter(&(Map.get(&1, :member_id) == me))
      |> Enum.map(&Map.get(&1, :id))
      |> Enum.filter(&is_integer/1)
      |> Enum.uniq()

    statuses =
      if ids == [] do
        %{}
      else
        recipient_counts =
          Repo.all(
            from [c, p, _caller] in accessible(member),
              join: m in Message,
              on: m.family_id == c.family_id and m.conversation_id == c.id,
              left_join: recipient_participant in Participant,
              on:
                recipient_participant.family_id == m.family_id and
                  recipient_participant.conversation_id == m.conversation_id and
                  recipient_participant.member_id != ^me and
                  recipient_participant.history_after_id < m.id,
              where: m.id in ^ids and m.member_id == ^me and m.id > p.history_after_id,
              group_by: m.id,
              select: %{
                message_id: m.id,
                eligible: count(recipient_participant.member_id),
                delivered:
                  sum(
                    fragment(
                      "CASE WHEN ? IS NOT NULL AND ? >= ? THEN 1 ELSE 0 END",
                      recipient_participant.member_id,
                      recipient_participant.last_delivered_message_id,
                      m.id
                    )
                  ),
                read:
                  sum(
                    fragment(
                      "CASE WHEN ? IS NOT NULL AND ? >= ? THEN 1 ELSE 0 END",
                      recipient_participant.member_id,
                      recipient_participant.last_read_message_id,
                      m.id
                    )
                  )
              }
          )

        Map.new(recipient_counts, fn %{
                                       message_id: id,
                                       eligible: eligible,
                                       delivered: delivered,
                                       read: read
                                     } ->
          status =
            cond do
              eligible > 0 and read == eligible -> "read"
              eligible > 0 and delivered == eligible -> "received"
              true -> "sent"
            end

          {id, status}
        end)
      end

    Enum.map(messages, fn message ->
      status =
        if Map.get(message, :member_id) == me do
          Map.get(statuses, Map.get(message, :id))
        end

      Map.put(message, :receipt_status, status)
    end)
  end

  def with_receipts(_member, messages) when is_list(messages),
    do: Enum.map(messages, &Map.put(&1, :receipt_status, nil))

  def photo(%Member{} = member, id) do
    Repo.one(
      from [_, _, _, m] in readable_messages(member),
        join: photo in MessagePhoto,
        on: photo.message_id == m.id,
        where: m.id == ^id,
        select: photo.data
    )
  end

  def mark_delivered(%Member{family_id: family, id: me} = member, conversation_id, message_id)
      when is_integer(conversation_id) and is_integer(message_id) do
    readable =
      from [c, _, _, m] in readable_messages(member),
        where: c.id == ^conversation_id and m.id == ^message_id and m.member_id != ^me,
        select: 1

    result =
      Repo.write_transaction(fn ->
        marker =
          from p in participants(family, conversation_id),
            where: p.member_id == ^me,
            where: exists(subquery(readable)),
            select: %{delivered: p.last_delivered_message_id, read: p.last_read_message_id}

        case Repo.one(marker) do
          nil ->
            :unchanged

          %{delivered: delivered, read: read} ->
            target = max(message_id, read)

            if target > delivered do
              Repo.update_all(
                from(p in participants(family, conversation_id), where: p.member_id == ^me),
                set: [last_delivered_message_id: target]
              )

              :updated
            else
              :unchanged
            end
        end
      end)

    case result do
      {:ok, :updated} ->
        Phoenix.PubSub.broadcast(Redus.PubSub, topic(family, conversation_id), :receipts_updated)
        :updated

      {:ok, :unchanged} ->
        :unchanged
    end
  end

  def mark_delivered(_member, _conversation_id, _message_id), do: :unchanged

  def mark_read(%Member{family_id: family, id: me} = member, conversation_id, message_id)
      when is_integer(conversation_id) and is_integer(message_id) do
    readable =
      from [c, _, _, m] in readable_messages(member),
        where: c.id == ^conversation_id and m.id == ^message_id,
        select: 1

    result =
      Repo.write_transaction(fn ->
        marker =
          from p in participants(family, conversation_id),
            where: p.member_id == ^me,
            where: exists(subquery(readable)),
            select: %{delivered: p.last_delivered_message_id, read: p.last_read_message_id}

        case Repo.one(marker) do
          nil ->
            {:unchanged, false}

          %{delivered: delivered, read: read} ->
            read_changed? = message_id > read
            target_read = max(read, message_id)
            target_delivered = max(delivered, message_id)

            if read_changed? or target_delivered > delivered do
              Repo.update_all(
                from(p in participants(family, conversation_id), where: p.member_id == ^me),
                set: [
                  last_read_message_id: target_read,
                  last_delivered_message_id: target_delivered
                ]
              )

              {:updated, read_changed?}
            else
              {:unchanged, false}
            end
        end
      end)

    case result do
      {:ok, {:updated, read_changed?}} ->
        Phoenix.PubSub.broadcast(Redus.PubSub, topic(family, conversation_id), :receipts_updated)

        if read_changed? do
          Phoenix.PubSub.broadcast_from(
            Redus.PubSub,
            self(),
            inbox_topic(family, me),
            :unread_updated
          )
        end

        :updated

      {:ok, {:unchanged, _read_changed?}} ->
        :unchanged
    end
  end

  def mark_read(_member, _conversation_id, _message_id), do: :unchanged

  def send_message(%Member{} = member, id, body, reply_to_id \\ nil),
    do: persist_message(member, id, body, nil, reply_to_id)

  def send_photo(%Member{} = member, id, body, %Image{} = photo, reply_to_id \\ nil),
    do: persist_message(member, id, body, photo, reply_to_id)

  defp persist_message(member, id, body, photo, reply_to_id) when is_binary(body) do
    body = String.trim(body)

    if (not is_nil(photo) or body != "") and byte_size(body) <= 8000 and
         not String.contains?(body, <<0>>) do
      result =
        Repo.write_transaction(fn ->
          with %Conversation{} <- Repo.one(from [c, _] in accessible(member), where: c.id == ^id) do
            if not is_nil(reply_to_id) and is_nil(reply_target(member, id, reply_to_id)) do
              Repo.rollback(:invalid_reply)
            end

            message =
              Repo.insert!(%Message{
                family_id: member.family_id,
                conversation_id: id,
                member_id: member.id,
                body: body,
                reply_to_id: reply_to_id
              })

            if photo do
              Repo.insert!(
                %MessagePhoto{
                  message_id: message.id,
                  width: photo.width,
                  height: photo.height,
                  data: photo.data
                },
                log: false
              )
            end

            recipients =
              Repo.all(
                from p in participants(member.family_id, id),
                  where: p.member_id != ^member.id,
                  select: p.member_id
              )

            {message, recipients}
          else
            _ -> Repo.rollback(:not_found)
          end
        end)

      case result do
        {:ok, {message, recipients}} ->
          Phoenix.PubSub.broadcast(Redus.PubSub, topic(member.family_id, id), :chat_updated)

          for recipient <- recipients do
            Phoenix.PubSub.broadcast(
              Redus.PubSub,
              inbox_topic(member.family_id, recipient),
              :unread_updated
            )
          end

          Redus.Push.enqueue(message)

          {:ok, message}

        error ->
          error
      end
    else
      {:error, :invalid}
    end
  end

  defp persist_message(_member, _id, _body, _photo, _reply_to_id), do: {:error, :invalid}

  def topic(family, conversation), do: "family:#{family}:conversation:#{conversation}"
  def inbox_topic(family, member), do: "family:#{family}:inbox:#{member}"

  defp people_query(%Member{family_id: family, id: me}) do
    from m in Member,
      where: m.family_id == ^family and m.status == "approved" and m.id != ^me,
      order_by: [asc: m.username],
      select: %{id: m.id, username: m.username}
  end

  defp participants(family, id) do
    from p in Participant, where: p.family_id == ^family and p.conversation_id == ^id
  end

  defp family_groups(family) do
    from c in Conversation, where: c.family_id == ^family and is_nil(c.direct_key)
  end

  defp accessible_group(member, id) do
    from [c, _] in accessible(member), where: c.id == ^id and is_nil(c.direct_key)
  end

  defp accessible(%Member{family_id: family, id: me}) do
    from c in Conversation,
      as: :conversation,
      join: p in Participant,
      as: :participant,
      on: p.family_id == c.family_id and p.conversation_id == c.id,
      join: m in Member,
      on: m.family_id == p.family_id and m.id == p.member_id,
      where: c.family_id == ^family and p.member_id == ^me and m.status == "approved"
  end

  defp readable_messages(member) do
    from [c, p, _] in accessible(member),
      join: m in Message,
      on: m.family_id == c.family_id and m.conversation_id == c.id and m.id > p.history_after_id
  end

  defp delete_authorized(family, id, authorized) do
    result =
      Repo.write_transaction(fn ->
        unless Repo.exists?(authorized), do: Repo.rollback(:not_found)

        participants = participants(family, id)
        member_ids = Repo.all(from p in participants, select: p.member_id)

        Repo.delete_all(
          from m in Message, where: m.family_id == ^family and m.conversation_id == ^id
        )

        Repo.delete_all(participants)

        {1, _} =
          Repo.delete_all(from c in Conversation, where: c.family_id == ^family and c.id == ^id)

        member_ids
      end)

    case result do
      {:ok, member_ids} ->
        notify_inboxes(family, member_ids)
        :ok

      error ->
        error
    end
  end

  defp create(%Member{family_id: family, id: creator}, ids, attrs) do
    result =
      Repo.write_transaction(fn ->
        approved =
          Repo.all(
            from m in Member,
              where: m.family_id == ^family and m.id in ^ids and m.status == "approved",
              select: m.id,
              order_by: m.id
          )

        if approved != ids, do: Repo.rollback(:invalid)
        input = struct!(Conversation, Map.put(attrs, :family_id, family))

        conversation =
          if input.direct_key do
            Repo.insert!(input, on_conflict: :nothing, conflict_target: [:family_id, :direct_key])
            Repo.get_by!(Conversation, family_id: family, direct_key: input.direct_key)
          else
            Repo.insert!(input)
          end

        participants =
          Enum.map(ids, fn id ->
            %{
              family_id: family,
              conversation_id: conversation.id,
              member_id: id,
              group_creator: is_nil(input.direct_key) and id == creator
            }
          end)

        Repo.insert_all(Participant, participants, on_conflict: :nothing)
        conversation
      end)

    if match?({:ok, _}, result), do: notify_inboxes(family, ids)

    result
  end

  defp notify_inboxes(family, member_ids) do
    for id <- member_ids do
      Phoenix.PubSub.broadcast(Redus.PubSub, inbox_topic(family, id), :inbox_updated)
    end
  end
end
