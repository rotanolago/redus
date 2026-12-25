defmodule Redus.PushTest do
  use Redus.DataCase

  alias Redus.{
    Conversation,
    Family,
    Member,
    MemberToken,
    Message,
    Participant,
    Push,
    PushPresence,
    PushSubscription
  }

  setup do
    family = Repo.insert!(%Family{slug: "push-test", name: "Push test"})
    sender = create_member(family, "sender")
    recipient = create_member(family, "recipient")

    conversation =
      Repo.insert!(%Conversation{
        family_id: family.id,
        direct_key: "#{sender.id}:#{recipient.id}"
      })

    Repo.insert!(%Participant{
      family_id: family.id,
      conversation_id: conversation.id,
      member_id: sender.id
    })

    Repo.insert!(%Participant{
      family_id: family.id,
      conversation_id: conversation.id,
      member_id: recipient.id
    })

    message =
      Repo.insert!(%Message{
        family_id: family.id,
        conversation_id: conversation.id,
        member_id: sender.id,
        body: "hello"
      })

    session =
      Repo.insert!(%MemberToken{
        member_id: recipient.id,
        digest: :crypto.strong_rand_bytes(32),
        purpose: "session",
        expires_at: DateTime.add(DateTime.utc_now(:second), 60)
      })

    subscription =
      Repo.insert!(%PushSubscription{
        member_token_id: session.id,
        endpoint: "https://fcm.googleapis.com/fcm/send/test-token",
        p256dh: "test-key",
        auth: "test-auth"
      })

    %{message: message, session: session, subscription: subscription}
  end

  test "does not send a push notification while that session is visible", %{
    message: message,
    session: session
  } do
    PushPresence.update(session.id, :browser, 1, true)

    try do
      assert :ok =
               Push.deliver(message.id, fn _subscription, _payload ->
                 flunk("visible session should not receive a push notification")
               end)
    after
      PushPresence.update(session.id, :browser, 2, false)
    end
  end

  test "sends the unread count and removes a subscription rejected as gone", %{
    message: message,
    subscription: subscription
  } do
    test_process = self()

    transport = fn delivered_subscription, payload ->
      send(test_process, {:push_sent, delivered_subscription.id, payload})
      :gone
    end

    assert :ok = Push.deliver(message.id, transport)
    assert_receive {:push_sent, id, %{count: 1}}
    assert id == subscription.id
    refute Repo.get(PushSubscription, subscription.id)
  end

  defp create_member(family, username) do
    Repo.insert!(%Member{
      family_id: family.id,
      username: username,
      password_hash: "test",
      status: "approved"
    })
  end
end
