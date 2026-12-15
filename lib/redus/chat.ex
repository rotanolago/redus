defmodule Redus.Chat do
  import Ecto.Query

  alias Redus.{Conversation, Member, Message, Participant, Repo}

  @page_size 30

  def people(%Member{family_id: family, id: me}) do
    Repo.all(
      from m in Member,
        where: m.family_id == ^family and m.status == "approved" and m.id != ^me,
        order_by: [asc: m.username],
        select: %{id: m.id, username: m.username}
    )
  end

  def conversations(%Member{id: me} = member) do
    Repo.all(
      from [c, p] in accessible(member),
        left_join: other in Participant,
        on:
          not is_nil(c.direct_key) and other.family_id == c.family_id and
            other.conversation_id == c.id and other.member_id != ^me,
        left_join: person in Member,
        on: person.family_id == other.family_id and person.id == other.member_id,
        order_by: [desc: c.id],
        select: %{id: c.id, title: coalesce(c.name, person.username)}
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
         length(others) in 1..49 and Enum.all?(others, &is_integer/1) and me not in others do
      create(member, Enum.sort(Enum.uniq([me | others])), %{name: name})
    else
      {:error, :invalid}
    end
  end

  def group(_member, _name, _others), do: {:error, :invalid}

  def history(%Member{} = member, id, before_id \\ nil) do
    with %Conversation{} <- Repo.one(from [c, _] in accessible(member), where: c.id == ^id) do
      query =
        from m in Message,
          join: author in assoc(m, :member),
          where: m.family_id == ^member.family_id and m.conversation_id == ^id,
          order_by: [desc: m.id],
          limit: ^(@page_size + 1),
          select: %{
            id: m.id,
            member_id: m.member_id,
            author: author.username,
            body: m.body,
            at: m.inserted_at
          }

      query = if before_id, do: where(query, [m], m.id < ^before_id), else: query
      {page, remaining} = query |> Repo.all() |> Enum.split(@page_size)
      next = if remaining != [], do: List.last(page).id
      {:ok, Enum.reverse(page), next}
    else
      _ -> {:error, :not_found}
    end
  end

  def send_message(%Member{} = member, id, body) when is_binary(body) do
    body = String.trim(body)

    if byte_size(body) in 1..8000 and not String.contains?(body, <<0>>) do
      result =
        Repo.write_transaction(fn ->
          with %Conversation{} <- Repo.one(from [c, _] in accessible(member), where: c.id == ^id) do
            Repo.insert!(%Message{
              family_id: member.family_id,
              conversation_id: id,
              member_id: member.id,
              body: body
            })
          else
            _ -> Repo.rollback(:not_found)
          end
        end)

      if match?({:ok, _}, result) do
        Phoenix.PubSub.broadcast(Redus.PubSub, topic(member.family_id, id), :chat_updated)
      end

      result
    else
      {:error, :invalid}
    end
  end

  def send_message(_member, _id, _body), do: {:error, :invalid}

  def topic(family, conversation), do: "family:#{family}:conversation:#{conversation}"
  def inbox_topic(family, member), do: "family:#{family}:inbox:#{member}"

  defp accessible(%Member{family_id: family, id: me}) do
    from c in Conversation,
      join: p in Participant,
      on: p.family_id == c.family_id and p.conversation_id == c.id,
      join: m in Member,
      on: m.family_id == p.family_id and m.id == p.member_id,
      where: c.family_id == ^family and p.member_id == ^me and m.status == "approved"
  end

  defp create(%Member{family_id: family}, ids, attrs) do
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
          Enum.map(ids, &%{family_id: family, conversation_id: conversation.id, member_id: &1})

        Repo.insert_all(Participant, participants, on_conflict: :nothing)
        conversation
      end)

    if match?({:ok, _}, result) do
      for id <- ids,
          do: Phoenix.PubSub.broadcast(Redus.PubSub, inbox_topic(family, id), :inbox_updated)
    end

    result
  end
end
