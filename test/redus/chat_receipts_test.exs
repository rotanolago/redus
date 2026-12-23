defmodule Redus.ChatReceiptsTest do
  use Redus.DataCase

  alias Redus.{Chat, Family, Member, Participant, Repo}

  setup do
    family = Repo.insert!(%Family{slug: "receipts", name: "Receipts"})
    alice = create_member(family, "alice")
    bob = create_member(family, "bob")
    carol = create_member(family, "carol")
    other_family = Repo.insert!(%Family{slug: "other-receipts", name: "Other"})
    outsider = create_member(other_family, "outsider")
    other_member = create_member(other_family, "peer")

    %{
      family: family,
      alice: alice,
      bob: bob,
      carol: carol,
      outsider: outsider,
      other_member: other_member
    }
  end

  test "direct messages progress from sent through received to read and persist", %{
    alice: alice,
    bob: bob
  } do
    assert {:ok, conversation} = Chat.direct(alice, bob.id)
    assert {:ok, message} = Chat.send_message(alice, conversation.id, "hello")
    Phoenix.PubSub.subscribe(Redus.PubSub, Chat.topic(alice.family_id, conversation.id))
    Phoenix.PubSub.subscribe(Redus.PubSub, Chat.inbox_topic(bob.family_id, bob.id))

    assert [target] = Chat.delivery_targets(bob)
    assert target == %{conversation_id: conversation.id, message_id: message.id}
    assert receipt(alice, conversation.id, message.id) == "sent"
    assert participant(bob, conversation.id).last_delivered_message_id == 0

    assert :updated = Chat.mark_delivered(bob, conversation.id, message.id)
    assert_receive :receipts_updated
    refute_receive :unread_updated
    assert :unchanged = Chat.mark_delivered(bob, conversation.id, message.id)
    refute_receive :receipts_updated
    assert participant(bob, conversation.id).last_delivered_message_id == message.id
    assert receipt(alice, conversation.id, message.id) == "received"
    assert Chat.delivery_targets(bob) == []

    assert {:ok, [%{receipt_status: nil}], nil} = Chat.history(bob, conversation.id)
    assert :updated = Chat.mark_read(bob, conversation.id, message.id)
    assert_receive :receipts_updated
    assert receipt(alice, conversation.id, message.id) == "read"
    assert participant(bob, conversation.id).last_read_message_id == message.id
    assert participant(bob, conversation.id).last_delivered_message_id == message.id
    assert :unchanged = Chat.mark_read(bob, conversation.id, message.id)
    refute_receive :receipts_updated
  end

  test "all original group recipients must acknowledge and read; late joiners do not count", %{
    alice: alice,
    bob: bob,
    carol: carol
  } do
    assert {:ok, group} = Chat.group(alice, "Group", [bob.id])
    assert {:ok, message} = Chat.send_message(alice, group.id, "before join")
    assert {:ok, _} = Chat.add_group_member(alice, group.id, carol.id)

    assert receipt(alice, group.id, message.id) == "sent"
    assert :updated = Chat.mark_delivered(bob, group.id, message.id)
    assert receipt(alice, group.id, message.id) == "received"
    assert :updated = Chat.mark_read(bob, group.id, message.id)
    assert receipt(alice, group.id, message.id) == "read"
    assert participant(carol, group.id).history_after_id == message.id
    assert Chat.delivery_targets(carol) == []

    assert {:ok, later} = Chat.send_message(alice, group.id, "after join")
    assert receipt(alice, group.id, later.id) == "sent"
    assert :updated = Chat.mark_delivered(bob, group.id, later.id)
    assert receipt(alice, group.id, later.id) == "sent"
    assert :updated = Chat.mark_delivered(carol, group.id, later.id)
    assert receipt(alice, group.id, later.id) == "received"
    assert :updated = Chat.mark_read(bob, group.id, later.id)
    assert receipt(alice, group.id, later.id) == "received"
    assert :updated = Chat.mark_read(carol, group.id, later.id)
    assert receipt(alice, group.id, later.id) == "read"
  end

  test "watermarks are monotonic under replay and out-of-order acknowledgements, and reads imply delivery",
       %{
         alice: alice,
         bob: bob
       } do
    assert {:ok, conversation} = Chat.direct(alice, bob.id)
    assert {:ok, first} = Chat.send_message(alice, conversation.id, "first")
    assert {:ok, second} = Chat.send_message(alice, conversation.id, "second")

    assert Chat.delivery_targets(bob) == [
             %{conversation_id: conversation.id, message_id: second.id}
           ]

    assert :updated = Chat.mark_delivered(bob, conversation.id, second.id)
    assert :unchanged = Chat.mark_delivered(bob, conversation.id, first.id)
    assert :unchanged = Chat.mark_read(bob, conversation.id, first.id - 1)
    assert :updated = Chat.mark_read(bob, conversation.id, second.id)
    assert :unchanged = Chat.mark_delivered(bob, conversation.id, first.id)

    saved = participant(bob, conversation.id)
    assert saved.last_delivered_message_id == second.id
    assert saved.last_read_message_id == second.id
    assert Chat.delivery_targets(bob) == []
    assert receipt(alice, conversation.id, first.id) == "read"
  end

  test "a message with no eligible recipient remains sent", %{alice: alice, bob: bob} do
    assert {:ok, group} = Chat.group(alice, "No eligible recipients", [bob.id])
    assert {:ok, message} = Chat.send_message(alice, group.id, "hello")

    Repo.update_all(
      from(p in Participant,
        where:
          p.family_id == ^bob.family_id and p.conversation_id == ^group.id and
            p.member_id == ^bob.id
      ),
      set: [history_after_id: message.id]
    )

    assert receipt(alice, group.id, message.id) == "sent"
    assert :unchanged = Chat.mark_delivered(bob, group.id, message.id)
  end

  test "concurrent acknowledgements serialize to one update and one receipt event", %{
    alice: alice,
    bob: bob
  } do
    assert {:ok, conversation} = Chat.direct(alice, bob.id)
    assert {:ok, message} = Chat.send_message(alice, conversation.id, "concurrent")
    Phoenix.PubSub.subscribe(Redus.PubSub, Chat.topic(alice.family_id, conversation.id))

    results =
      1..2
      |> Task.async_stream(
        fn _ -> Chat.mark_delivered(bob, conversation.id, message.id) end,
        ordered: false
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert Enum.sort(results) == [:unchanged, :updated]
    assert_receive :receipts_updated
    refute_receive :receipts_updated
  end

  test "self acknowledgements, foreign messages, and suspended members cannot advance receipts",
       %{
         alice: alice,
         bob: bob,
         outsider: outsider,
         other_member: other_member
       } do
    assert {:ok, conversation} = Chat.direct(alice, bob.id)
    assert {:ok, message} = Chat.send_message(alice, conversation.id, "private")
    assert :unchanged = Chat.mark_delivered(alice, conversation.id, message.id)
    assert :unchanged = Chat.mark_delivered(outsider, conversation.id, message.id)
    assert :unchanged = Chat.mark_read(outsider, conversation.id, message.id)

    assert {:ok, foreign_conversation} = Chat.direct(outsider, other_member.id)

    assert {:ok, foreign_message} =
             Chat.send_message(outsider, foreign_conversation.id, "foreign")

    assert :unchanged =
             Chat.mark_delivered(bob, foreign_conversation.id, foreign_message.id)

    Repo.update!(Ecto.Changeset.change(bob, status: "suspended"))
    assert Chat.delivery_targets(bob) == []
    assert :unchanged = Chat.mark_delivered(bob, conversation.id, message.id)
    assert receipt(alice, conversation.id, message.id) == "sent"
  end

  test "suspended original recipients remain in group receipt aggregation", %{
    alice: alice,
    bob: bob,
    carol: carol
  } do
    assert {:ok, group} = Chat.group(alice, "Suspended recipient", [bob.id, carol.id])
    assert {:ok, message} = Chat.send_message(alice, group.id, "hello")
    assert :updated = Chat.mark_delivered(bob, group.id, message.id)
    assert :updated = Chat.mark_delivered(carol, group.id, message.id)
    assert :updated = Chat.mark_read(bob, group.id, message.id)

    Repo.update!(Ecto.Changeset.change(carol, status: "suspended"))
    assert Chat.delivery_targets(carol) == []
    assert receipt(alice, group.id, message.id) == "received"
    assert :unchanged = Chat.mark_read(carol, group.id, message.id)
    assert receipt(alice, group.id, message.id) == "received"
  end

  defp create_member(family, username) do
    Repo.insert!(%Member{
      family_id: family.id,
      username: username,
      password_hash: "test",
      status: "approved"
    })
  end

  defp receipt(member, conversation_id, message_id) do
    assert {:ok, messages, _next} = Chat.history(member, conversation_id)
    Enum.find(messages, &(&1.id == message_id)).receipt_status
  end

  defp participant(member, conversation_id) do
    Repo.one!(
      from p in Participant,
        where:
          p.family_id == ^member.family_id and p.conversation_id == ^conversation_id and
            p.member_id == ^member.id
    )
  end
end
