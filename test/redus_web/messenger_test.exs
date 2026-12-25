defmodule RedusWeb.MessengerTest do
  use RedusWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Redus.{
    Accounts,
    Avatars,
    Chat,
    Conversation,
    MediaFixtures,
    MemberToken,
    Message,
    MessagePhoto,
    Participant,
    Repo
  }

  import Ecto.Query

  @password "a long passphrase"
  @new_password "a different passphrase"
  @email "family@example.org"

  setup do
    for slug <- ["rivera", "patel"] do
      assert {:ok, :ok} = Accounts.provision(slug, String.capitalize(slug), @email, @password)
    end

    :ok
  end

  test "family admins approve pending users, and usernames are unique only in the family" do
    rivera = admin_session("rivera")
    patel = admin_session("patel")
    invite = admin_link(rivera, "rivera", "rotate_invite")
    patel_invite = admin_link(patel, "patel", "rotate_invite")

    for {slug, token} <- [{"rivera", invite}, {"patel", patel_invite}] do
      conn =
        post(build_conn(), ~p"/f/#{slug}/join", %{
          username: "Marge",
          password: @password,
          token: token
        })

      assert html_response(conn, 200) =~ "an admin will need to approve"
    end

    assert {:error, :invalid} = Accounts.register("rivera", invite, "marge", @password)
    assert {:error, :invalid} = Accounts.register("patel", invite, "bart", @password)
    assert {:error, :invalid} = Accounts.register("rivera", invite <> "x", "bart", @password)

    [marge] = Accounts.list_members(admin("rivera"))
    assert html_response(get(recycle(rivera), ~p"/f/rivera/admin"), 200) =~ "Marge"
    assert response(login("rivera", "marge"), 401) =~ "Sign-in failed"

    assert redirected_to(get(recycle(rivera), ~p"/f/patel/admin")) == ~p"/f/patel/admin/login"

    assert response(
             post(recycle(patel), ~p"/f/patel/admin", %{
               action: "approved",
               member_id: to_string(marge.id)
             }),
             404
           ) =~ "Member not available"

    assert redirected_to(set_status(rivera, "rivera", marge.id, "approved")) ==
             ~p"/f/rivera/admin"

    assert redirected_to(login("rivera", "marge")) == ~p"/f/rivera/chat"
    assert response(login("patel", "marge"), 401) =~ "Sign-in failed"

    assert redirected_to(get(recycle(login("rivera", "marge")), ~p"/f/rivera/admin")) ==
             ~p"/f/rivera/admin/login"

    admin_link(rivera, "rivera", "rotate_invite")
    assert {:error, :invalid} = Accounts.register("rivera", invite, "bart", @password)
  end

  test "the public landing page signs approved members into their own family's chat" do
    member = approved("rivera", "homepage")
    pending_admin = admin("patel")
    invite = Accounts.rotate_invite(pending_admin, :rotate)
    assert {:ok, _} = Accounts.register("patel", invite, member.username, @password)

    home = html_response(get(build_conn(), ~p"/"), 200)
    assert home =~ ~s(action="/login")
    assert home =~ ~s(name="family_slug")
    assert home =~ ~s(href="/request-password-reset")
    assert html_response(get(recycle(admin_session("rivera")), ~p"/"), 200) =~ ~s(action="/login")

    params = %{family_slug: " PATEL ", username: "homepage", password: @password}
    denied = html_response(post(build_conn(), ~p"/login", params), 401)
    assert denied =~ "Sign-in failed"
    assert denied =~ ~s(value="patel")
    assert denied =~ ~s(value="homepage")
    refute denied =~ @password

    signed_in = post(build_conn(), ~p"/login", %{params | family_slug: " RIVERA "})
    assert redirected_to(signed_in) == ~p"/f/rivera/chat"
    assert redirected_to(get(recycle(signed_in), ~p"/")) == ~p"/f/rivera/chat"

    Repo.update_all(
      from(t in MemberToken, where: t.member_id == ^member.id and t.purpose == "session"),
      set: [expires_at: ~U[2000-01-01 00:00:00Z]]
    )

    assert html_response(get(recycle(signed_in), ~p"/"), 200) =~ ~s(action="/login")
  end

  test "reset requests are private to the family and can be dismissed or resolved" do
    member = approved("rivera", "recover")
    other = approved("patel", "recover")
    rivera = admin_session("rivera")
    patel = admin_session("patel")
    request_path = ~p"/request-password-reset"
    params = %{family_slug: "rivera", username: "RECOVER"}

    prefilled = get(build_conn(), ~p"/request-password-reset?#{[family_slug: "rivera"]}")
    assert html_response(prefilled, 200) =~ ~s(value="rivera")

    for form <- [params, %{params | username: "unknown"}, %{params | family_slug: "unknown"}] do
      response = html_response(post(build_conn(), request_path, form), 200)
      assert response =~ "If your account can request a password reset"
      refute response =~ "generated-link"
    end

    assert Repo.get!(Redus.Member, member.id).reset_requested_at
    refute Repo.get!(Redus.Member, other.id).reset_requested_at

    Repo.update!(
      Ecto.Changeset.change(Repo.get!(Redus.Member, member.id),
        reset_requested_at: ~U[2020-01-01 00:00:00Z]
      )
    )

    assert response(post(build_conn(), request_path, params), 200)
    assert Repo.get!(Redus.Member, member.id).reset_requested_at == ~U[2020-01-01 00:00:00Z]

    marker = ~s(id="reset-request-#{member.id}")
    assert html_response(get(recycle(rivera), ~p"/f/rivera/admin"), 200) =~ marker
    refute html_response(get(recycle(patel), ~p"/f/patel/admin"), 200) =~ marker

    dismiss = %{action: "dismiss_reset_request", member_id: to_string(member.id)}
    assert response(post(recycle(patel), ~p"/f/patel/admin", dismiss), 404)

    assert redirected_to(post(recycle(rivera), ~p"/f/rivera/admin", dismiss)) ==
             ~p"/f/rivera/admin"

    refute Repo.get!(Redus.Member, member.id).reset_requested_at
    assert redirected_to(login("rivera", member.username)) == ~p"/f/rivera/chat"

    assert response(post(build_conn(), request_path, params), 200)
    token = admin_link(rivera, "rivera", "reset", member.id)
    refute html_response(get(recycle(rivera), ~p"/f/rivera/admin"), 200) =~ marker
    assert {:ok, _} = Accounts.reset_password("rivera", token, @new_password)
    assert {:error, :invalid} = Accounts.reset_password("rivera", token, @password)
  end

  test "private direct and group chat persists, paginates, and stops on suspension" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    eve = approved("rivera", "eve")
    outsider = approved("patel", "alice")

    assert {:error, :invalid} = Chat.direct(alice, outsider.id)
    assert {:error, :invalid} = Chat.group(alice, "Cross-family", [bob.id, outsider.id])
    assert {:ok, dm} = Chat.direct(alice, bob.id)
    assert {:ok, %{id: id}} = Chat.direct(bob, alice.id)
    assert id == dm.id
    assert {:error, :not_found} = Chat.history(eve, id)
    assert {:error, :not_found} = Chat.send_message(eve, id, "not allowed")

    assert {:ok, group} = Chat.group(alice, "Weekend plans", [bob.id, eve.id])
    assert {:ok, _} = Chat.send_message(eve, group.id, "Group message")
    assert {:ok, [%{body: "Group message"}], nil} = Chat.history(bob, group.id)
    assert {:error, :not_found} = Chat.history(outsider, group.id)

    for n <- 1..31, do: assert({:ok, _} = Chat.send_message(alice, dm.id, "Message #{n}"))

    alice_conn = login("rivera", "alice") |> recycle()
    bob_conn = login("rivera", "bob") |> recycle()
    path = ~p"/f/rivera/chat/#{dm.id}"

    assert {:ok, sender, _} = live(alice_conn, path)
    refute has_element?(sender, ".chat-bubble", ~r/^Message 1$/)
    render_click(sender, "older")
    assert has_element?(sender, ".chat-bubble", ~r/^Message 1$/)
    assert {:ok, receiver, _} = live(bob_conn, path)
    refute has_element?(receiver, ".chat-header [data-avatar-kind]")
    refute has_element?(receiver, ".chat-header span", "alice")
    refute has_element?(receiver, ".chat-header", "alice")
    assert has_element?(receiver, ".chat-header time[datetime][phx-hook='LocalTime']")
    assert has_element?(receiver, "header [data-avatar-kind='member']")
    assert {:ok, wrong_family, _} = live(recycle(login("patel", "alice")), ~p"/f/patel/chat")

    assert render_submit(wrong_family, "direct", %{"other" => to_string(bob.id)}) =~
             "not available"

    rejected = live(recycle(login("rivera", "eve")), path)
    assert {:error, {:redirect, %{to: "/f/rivera/chat"}}} = rejected
    assert {:error, {:redirect, %{to: "/f/patel/login"}}} = live(alice_conn, ~p"/f/patel/chat")

    render_submit(sender, "send", %{"body" => "<script>hi</script>"})
    assert render(receiver) =~ "&lt;script&gt;hi&lt;/script&gt;"
    assert {:ok, _, history} = live(bob_conn, path)
    assert history =~ "&lt;script&gt;hi&lt;/script&gt;"

    render_submit(sender, "send", %{"body" => "Hola\nhijilunis"})
    messages = receiver |> render() |> LazyHTML.from_fragment()

    assert messages
           |> LazyHTML.query(".chat-bubble > p.whitespace-pre-wrap")
           |> Enum.any?(&(LazyHTML.text(&1) == "Hola\nhijilunis"))

    refute has_element?(receiver, ".chat-bubble.whitespace-pre-wrap")

    assert {:ok, _} = Accounts.set_status(admin("rivera"), bob.id, "suspended")
    assert_redirect(receiver, ~p"/f/rivera/login")
    assert {:error, {:redirect, %{to: "/f/rivera/login"}}} = live(bob_conn, path)
    assert {:error, :not_found} = Chat.send_message(bob, dm.id, "still suspended")
  end

  @tag :tmp_dir
  test "direct message member grid shows available avatars and initials", %{tmp_dir: dir} do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    john = approved("rivera", "john_doe")
    suspended = approved("rivera", "suspended")
    outsider = approved("patel", "outsider")
    assert {:ok, _} = Accounts.set_status(admin("rivera"), suspended.id, "suspended")

    image_path = Path.join(dir, "avatar.png")
    File.write!(image_path, MediaFixtures.png())
    assert {:ok, image} = Redus.Image.normalize(image_path, "avatar.png", :avatar)
    assert :ok = Avatars.replace(bob, image)
    version = Avatars.versions(alice)[bob.id]

    assert {:ok, view, _} = live(recycle(login("rivera", "alice")), ~p"/f/rivera/chat")
    bob_button = "#direct-members button[phx-value-other='#{bob.id}']"
    john_button = "#direct-members button[phx-value-other='#{john.id}']"

    assert has_element?(
             view,
             bob_button <> " img[src='/f/rivera/media/avatars/#{bob.id}/#{version}']"
           )

    assert has_element?(view, john_button, "JD")
    refute has_element?(view, "#direct-members button[phx-value-other='#{alice.id}']")
    refute has_element?(view, "#direct-members button[phx-value-other='#{suspended.id}']")
    refute has_element?(view, "#direct-members button[phx-value-other='#{outsider.id}']")

    render_click(element(view, bob_button))
    assert [%{id: id, peer_id: peer_id}] = Chat.conversations(alice)
    assert peer_id == bob.id
    assert_patch(view, ~p"/f/rivera/chat/#{id}")
    render_click(element(view, bob_button))
    assert_patch(view, ~p"/f/rivera/chat/#{id}")
    assert [%{id: ^id}] = Chat.conversations(alice)
  end

  test "unread badges update live and a read marker clears only the delivered messages" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    eve = approved("rivera", "eve")
    assert {:ok, dm} = Chat.direct(alice, bob.id)
    assert {:ok, other} = Chat.direct(alice, eve.id)
    assert {:ok, first} = Chat.send_message(alice, dm.id, "Existing message")
    for n <- 1..30, do: assert({:ok, _} = Chat.send_message(bob, dm.id, "Own message #{n}"))
    assert {:ok, foreign} = Chat.send_message(alice, other.id, "Not Bob's chat")

    index = ~p"/f/rivera/chat"
    path = ~p"/f/rivera/chat/#{dm.id}"
    bob_conn = recycle(login("rivera", "bob"))
    assert {:ok, inbox, _} = live(bob_conn, index)
    assert_push_event(inbox, "app-badge", %{count: 1})
    assert {:ok, chat_view, _} = live(recycle(login("rivera", "bob")), path)
    assert has_element?(inbox, "#unread-count-#{dm.id} [aria-hidden=true]", ~r/^1$/)
    assert has_element?(chat_view, "#unread-count-#{dm.id} .sr-only", "1 unread message")
    assert has_element?(chat_view, "header [data-avatar-kind='member']")
    assert has_element?(chat_view, "#active-unread-count-#{dm.id} .sr-only", "1 unread message")
    assert has_element?(chat_view, "header a[aria-label='All conversations'][href='#{index}']")

    assert {:ok, latest} = Chat.send_message(alice, dm.id, "New message")
    assert has_element?(inbox, "#unread-count-#{dm.id} [aria-hidden=true]", ~r/^2$/)
    assert_push_event(inbox, "app-badge", %{count: 2})
    assert has_element?(chat_view, "#active-unread-count-#{dm.id} [aria-hidden=true]", ~r/^2$/)
    assert has_element?(chat_view, ".chat-start .chat-bubble.bg-primary.text-primary-content")
    assert has_element?(chat_view, ".chat-end .chat-bubble.message-bubble-own")
    assert has_element?(chat_view, ".chat-header.mb-1")
    assert Chat.mark_read(eve, dm.id, latest.id) == :unchanged

    mark_read = fn conversation, message ->
      render_hook(chat_view, "mark_read", %{
        "conversation_id" => to_string(conversation.id),
        "message_id" => to_string(message.id)
      })
    end

    mark_read.(dm, foreign)
    mark_read.(other, latest)
    mark_read.(dm, first)
    assert has_element?(inbox, "#unread-count-#{dm.id} [aria-hidden=true]", ~r/^2$/)

    render_click(chat_view, "older")
    mark_read.(dm, first)
    assert has_element?(inbox, "#unread-count-#{dm.id} [aria-hidden=true]", ~r/^1$/)
    assert_push_event(inbox, "app-badge", %{count: 1})
    mark_read.(dm, latest)
    mark_read.(dm, first)
    refute has_element?(inbox, "#unread-count-#{dm.id}")
    assert_push_event(inbox, "app-badge", %{count: 0})
    refute has_element?(chat_view, "#active-unread-count-#{dm.id}")
    assert [%{unread_count: 0}] = Chat.conversations(bob)
    assert %{unread_count: 30} = Enum.find(Chat.conversations(alice), &(&1.id == dm.id))

    assert {:ok, _} = Chat.send_message(alice, dm.id, "Unread before delete")
    assert has_element?(inbox, "#unread-count-#{dm.id}")
    assert :ok = Chat.delete_conversation(alice, dm.id)
    refute has_element?(inbox, "#unread-count-#{dm.id}")
  end

  test "delivery acknowledgements are limited to offered targets and do not mark messages read" do
    alice = approved("rivera", "receipt_alice")
    bob = approved("rivera", "receipt_bob")
    eve = approved("rivera", "receipt_eve")
    assert {:ok, dm} = Chat.direct(alice, bob.id)
    assert {:ok, other} = Chat.direct(bob, eve.id)
    assert {:ok, foreign} = Chat.direct(alice, eve.id)
    assert {:ok, first} = Chat.send_message(alice, dm.id, "First receipt")
    assert {:ok, other_message} = Chat.send_message(eve, other.id, "Other conversation")
    assert {:ok, bob_own} = Chat.send_message(bob, other.id, "My own message")
    assert {:ok, foreign_message} = Chat.send_message(eve, foreign.id, "Not Bob's conversation")

    dm_path = ~p"/f/rivera/chat/#{dm.id}"
    assert {:ok, alice_view, _} = live(recycle(login("rivera", "receipt_alice")), dm_path)

    assert has_element?(
             alice_view,
             "#message-#{first.id} [data-receipt-status='sent'][aria-label='Sent']"
           )

    other_path = ~p"/f/rivera/chat/#{other.id}"
    assert {:ok, bob_view, _} = live(recycle(login("rivera", "receipt_bob")), other_path)
    assert has_element?(bob_view, "#message-#{other_message.id}.chat-start")
    refute has_element?(bob_view, "#message-#{other_message.id} [data-receipt-status]")
    assert has_element?(bob_view, "#message-#{bob_own.id} [data-receipt-status='sent']")

    assert_push_event(bob_view, "delivery-targets", %{targets: initial_targets})

    assert Enum.any?(
             initial_targets,
             &(&1.conversation_id == dm.id and &1.message_id == first.id)
           )

    render_hook(bob_view, "mark_delivered", %{"targets" => "invalid"})

    render_hook(bob_view, "mark_delivered", %{
      "targets" => [%{"conversation_id" => dm.id, "message_id" => first.id + 10_000}]
    })

    render_hook(bob_view, "mark_delivered", %{
      "targets" => [%{"conversation_id" => foreign.id, "message_id" => foreign_message.id}]
    })

    assert Enum.any?(Chat.delivery_targets(bob), &(&1.conversation_id == dm.id))

    assert {:ok, latest} = Chat.send_message(alice, dm.id, "Latest receipt")
    render_hook(bob_view, "delivery_sync", %{})
    assert_push_event(bob_view, "delivery-targets", %{targets: current_targets})

    assert Enum.any?(
             current_targets,
             &(&1.conversation_id == dm.id and &1.message_id == latest.id)
           )

    render_hook(bob_view, "mark_delivered", %{
      "targets" => [%{"conversation_id" => dm.id, "message_id" => first.id}]
    })

    assert Enum.any?(
             Chat.delivery_targets(bob),
             &(&1.conversation_id == dm.id and &1.message_id == latest.id)
           )

    assert has_element?(alice_view, "#message-#{first.id} [data-receipt-status='sent']")

    render_hook(bob_view, "mark_delivered", %{
      "targets" => [%{"conversation_id" => dm.id, "message_id" => latest.id}]
    })

    assert Enum.all?(Chat.delivery_targets(bob), &(&1.conversation_id != dm.id))

    assert has_element?(
             alice_view,
             "#message-#{first.id} [data-receipt-status='received'][aria-label='Received']"
           )

    assert has_element?(bob_view, "#unread-count-#{dm.id} [aria-hidden=true]", "2")

    assert {:ok, bob_dm_view, _} = live(recycle(login("rivera", "receipt_bob")), dm_path)

    render_hook(bob_dm_view, "mark_read", %{
      "conversation_id" => to_string(dm.id),
      "message_id" => to_string(latest.id)
    })

    assert has_element?(
             alice_view,
             "#message-#{first.id} [data-receipt-status='read'].text-orange-600.dark\\:text-orange-400"
           )

    assert has_element?(alice_view, "#message-#{latest.id} [data-receipt-icon]")
  end

  test "group receipt status belongs only to sender and waits for every eligible recipient" do
    alice = approved("rivera", "group_receipt_alice")
    bob = approved("rivera", "group_receipt_bob")
    eve = approved("rivera", "group_receipt_eve")
    assert {:ok, group} = Chat.group(alice, "Receipt group", [bob.id, eve.id])
    assert {:ok, message} = Chat.send_message(alice, group.id, "Group receipt")

    path = ~p"/f/rivera/chat/#{group.id}"
    assert {:ok, sender, _} = live(recycle(login("rivera", "group_receipt_alice")), path)
    assert has_element?(sender, "#message-#{message.id} [data-receipt-status='sent']")
    assert {:ok, bob_view, _} = live(recycle(login("rivera", "group_receipt_bob")), path)
    assert {:ok, eve_view, _} = live(recycle(login("rivera", "group_receipt_eve")), path)
    refute has_element?(bob_view, "#message-#{message.id} [data-receipt-status]")
    refute has_element?(eve_view, "#message-#{message.id} [data-receipt-status]")

    for {view, member} <- [{bob_view, bob}, {eve_view, eve}] do
      assert_push_event(view, "delivery-targets", %{targets: targets})
      assert Enum.any?(targets, &(&1.conversation_id == group.id and &1.message_id == message.id))

      render_hook(view, "mark_delivered", %{
        "targets" => [%{"conversation_id" => group.id, "message_id" => message.id}]
      })

      if member == bob do
        assert has_element?(sender, "#message-#{message.id} [data-receipt-status='sent']")
      end
    end

    assert has_element?(sender, "#message-#{message.id} [data-receipt-status='received']")
  end

  test "group conversations have a group avatar in the list and chat header" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    assert {:ok, group} = Chat.group(alice, "Family", [bob.id])
    assert {:ok, message} = Chat.send_message(alice, group.id, "Hello family")
    assert {:ok, view, _} = live(recycle(login("rivera", "bob")), ~p"/f/rivera/chat/#{group.id}")

    assert has_element?(view, "nav[aria-label='Conversations'] [data-avatar-kind='group']")
    assert has_element?(view, "header [data-avatar-kind='group']")

    assert has_element?(
             view,
             "header button[phx-click='toggle_add_members'][title='Add members'] .hero-user-plus"
           )

    assert has_element?(view, "#message-#{message.id} .chat-header span", "alice")
    assert has_element?(view, "#message-time-#{message.id}[datetime][phx-hook='LocalTime']")
    refute has_element?(view, ".chat-header [data-avatar-kind]")
  end

  test "push subscriptions require a member session and suppress delivery per visible device" do
    alice = approved("rivera", "push_alice")
    bob = approved("rivera", "push_bob")
    eve = approved("rivera", "push_eve")
    assert {:ok, group} = Chat.group(alice, "Push group", [bob.id])
    assert {:ok, message} = Chat.send_message(alice, group.id, "Private body")
    assert {:ok, _} = Chat.add_group_member(alice, group.id, eve.id)
    assert {:ok, direct} = Chat.direct(alice, bob.id)
    assert {:ok, _} = Chat.send_message(alice, direct.id, "Another unread conversation")
    assert {:ok, _} = Chat.send_message(bob, direct.id, "Own messages do not count")

    alice_conn = recycle(login("rivera", "push_alice"))
    bob_phone = recycle(login("rivera", "push_bob"))
    bob_desktop = recycle(login("rivera", "push_bob"))
    eve_conn = recycle(login("rivera", "push_eve"))
    path = ~p"/f/rivera/push"

    subscription = fn suffix ->
      {key, _} = :crypto.generate_key(:ecdh, :prime256v1)

      %{
        "endpoint" => "https://fcm.googleapis.com/fcm/send/test:#{suffix}",
        "keys" => %{
          "p256dh" => Base.url_encode64(key, padding: false),
          "auth" => Base.url_encode64(<<0::128>>, padding: false)
        }
      }
    end

    request = fn conn, params ->
      post(put_req_header(conn, "accept", "application/json"), path, params)
    end

    enable = fn conn, sub -> request.(conn, %{"action" => "enable", "subscription" => sub}) end
    phone = subscription.("phone")
    desktop = subscription.("desktop")
    previous_config = Application.get_env(:web_push, :vapid)
    Application.put_env(:web_push, :vapid, public_key: "test")

    try do
      assert response(enable.(build_conn(), phone), 404)
      assert response(enable.(recycle(admin_session("rivera")), phone), 404)

      assert response(
               post(bob_phone, ~p"/f/patel/push", %{"action" => "enable", "subscription" => phone}),
               404
             )

      for endpoint <- [
            "https://fcm.googleapis.com.example.test/fcm/send/test",
            "https://fcm.googleapis.com:444/fcm/send/test",
            "https://127.0.0.1/push",
            "https://fcm.googleapis.com/fcm/send/../test"
          ] do
        assert response(enable.(bob_phone, %{phone | "endpoint" => endpoint}), 422)
      end

      assert json_response(enable.(bob_phone, phone), 200) == %{"enabled" => true}
      assert response(enable.(bob_desktop, phone), 422)
      assert json_response(enable.(bob_desktop, desktop), 200) == %{"enabled" => true}

      assert json_response(enable.(alice_conn, subscription.("sender")), 200) == %{
               "enabled" => true
             }

      assert json_response(enable.(eve_conn, subscription.("late")), 200) == %{"enabled" => true}

      tab = "beea5a47-90a0-4bbb-af18-9a9ab3898ab4"

      presence = fn visible, sequence ->
        request.(bob_desktop, %{
          "action" => "presence",
          "endpoint" => desktop["endpoint"],
          "tab" => tab,
          "sequence" => sequence,
          "visible" => visible
        })
      end

      assert response(presence.(true, 1), 204)
      phone_endpoint = phone["endpoint"]
      desktop_endpoint = desktop["endpoint"]
      notice = %{count: 2}

      assert :ok =
               Redus.Push.deliver(message.id, fn sub, payload ->
                 send(self(), {:delivered, sub.endpoint, payload})
                 :gone
               end)

      assert_received {:delivered, ^phone_endpoint, ^notice}
      refute_received {:delivered, _, _}
      assert response(presence.(false, 2), 204)
      assert response(presence.(true, 1), 204)

      assert :ok =
               Redus.Push.deliver(message.id, fn sub, payload ->
                 send(self(), {:delivered, sub.endpoint, payload})
                 :ok
               end)

      assert_received {:delivered, ^desktop_endpoint, ^notice}
      refute_received {:delivered, _, _}

      assert redirected_to(post(bob_desktop, ~p"/f/rivera/logout")) == ~p"/f/rivera/login"
      assert response(presence.(true, 3), 404)

      assert :ok =
               Redus.Push.deliver(message.id, fn _, _ -> flunk("No eligible device remains") end)
    after
      if previous_config,
        do: Application.put_env(:web_push, :vapid, previous_config),
        else: Application.delete_env(:web_push, :vapid)
    end
  end

  test "the service worker and install manifest are served without a session" do
    worker = get(build_conn(), ~p"/sw.js")
    assert response(worker, 200) =~ ~s|self.addEventListener("push"|
    assert get_resp_header(worker, "cache-control") == ["no-cache"]

    manifest = get(build_conn(), ~p"/pwa/manifest.webmanifest")
    assert response(manifest, 200) =~ ~s("display": "standalone")
    assert [type] = get_resp_header(manifest, "content-type")
    assert type =~ "application/manifest+json"
  end

  test "group creation validates participant input before creating a conversation" do
    alice = approved("rivera", "group_creator")
    bob = approved("rivera", "group_member")
    assert {:ok, view, _} = live(recycle(login("rivera", "group_creator")), ~p"/f/rivera/chat")

    invalid_params = [
      %{"name" => "Family"},
      %{"name" => "Family", "participants" => nil},
      %{"name" => "Family", "participants" => to_string(bob.id)},
      %{"name" => "Family", "participants" => [to_string(bob.id), "invalid"]},
      %{"name" => "Family", "participants" => List.duplicate(to_string(bob.id), 50)}
    ]

    for params <- invalid_params do
      assert render_hook(view, "group", params) =~
               "Enter a group name and select one to 49 available family members."

      assert Chat.conversations(alice) == []
    end

    render_hook(view, "group", %{
      "name" => "Family",
      "participants" => [to_string(bob.id)]
    })

    assert [%{id: group_id, title: "Family", group?: true}] = Chat.conversations(alice)
    assert_patch(view, ~p"/f/rivera/chat/#{group_id}")
  end

  test "an existing group participant can add a family member without sharing old messages" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    eve = approved("rivera", "eve")
    outsider = approved("patel", "outsider")
    suspended = approved("rivera", "suspended")
    assert {:ok, _} = Accounts.set_status(admin("rivera"), suspended.id, "suspended")

    assert {:ok, group} = Chat.group(alice, "Weekend plans", [bob.id])
    assert {:ok, earlier} = Chat.send_message(alice, group.id, "Before Eve joined")
    assert {:error, :invalid} = Chat.add_group_member(eve, group.id, outsider.id)
    assert {:error, :invalid} = Chat.add_group_member(bob, group.id, outsider.id)
    assert {:error, :invalid} = Chat.add_group_member(bob, group.id, suspended.id)

    assert {:ok, dm} = Chat.direct(alice, bob.id)
    assert {:error, :invalid} = Chat.add_group_member(bob, dm.id, eve.id)

    path = ~p"/f/rivera/chat/#{group.id}"
    assert {:ok, group_view, _} = live(recycle(login("rivera", "bob")), path)
    assert {:ok, inbox, _} = live(recycle(login("rivera", "eve")), ~p"/f/rivera/chat")
    refute has_element?(inbox, "a", "Weekend plans")

    render_click(element(group_view, "button", "Add members"))

    assert has_element?(
             group_view,
             "dialog#group-member-panel[aria-labelledby='group-member-title'] #add-group-member"
           )

    assert has_element?(
             group_view,
             "dialog#group-member-panel[phx-hook='ModalDialog'][data-cancel-event='cancel_add_members']"
           )

    render_click(element(group_view, "#group-member-panel button", "Close"))
    refute has_element?(group_view, "dialog#group-member-panel")
    render_click(element(group_view, "button", "Add members"))
    assert has_element?(group_view, "#group-member option[value='#{eve.id}']", "eve")
    refute has_element?(group_view, "#group-member option[value='#{alice.id}']")
    refute has_element?(group_view, "#group-member option[value='#{suspended.id}']")

    assert render_submit(form(group_view, "#add-group-member", %{member_id: eve.id})) =~
             "Member added to the group."

    refute has_element?(group_view, "dialog#group-member-panel")
    render_click(element(group_view, "button", "Add members"))
    refute has_element?(group_view, "#group-member option[value='#{eve.id}']")
    render_hook(group_view, "cancel_add_members", %{})
    refute has_element?(group_view, "dialog#group-member-panel")
    assert has_element?(inbox, "a", "Weekend plans")
    refute has_element?(inbox, "#unread-count-#{group.id}")
    assert Chat.mark_read(eve, group.id, earlier.id) == :unchanged
    assert {:ok, [], nil} = Chat.history(eve, group.id, earlier.id + 1)

    assert {:ok, _} = Chat.send_message(eve, group.id, "After Eve joined")
    refute has_element?(inbox, "#unread-count-#{group.id}")
    assert {:ok, _} = Chat.send_message(alice, group.id, "New for Eve")
    assert has_element?(inbox, "#unread-count-#{group.id} [aria-hidden=true]", ~r/^1$/)

    assert {:ok, [%{body: "After Eve joined"}, %{body: "New for Eve"}], nil} =
             Chat.history(eve, group.id)

    assert {:error, :invalid} = Chat.add_group_member(bob, group.id, eve.id)

    assert {:ok, _, history} = live(recycle(login("rivera", "eve")), path)
    assert history =~ "After Eve joined"
    refute history =~ "Before Eve joined"
    assert render(group_view) =~ "Before Eve joined"
  end

  test "confirming direct conversation deletion removes every page for both participants" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    eve = approved("rivera", "eve")
    assert {:ok, dm} = Chat.direct(alice, bob.id)
    assert {:ok, group} = Chat.group(alice, "Keep this group", [bob.id])
    assert {:ok, _} = Chat.send_message(alice, group.id, "Keep this message")
    for n <- 1..31, do: assert({:ok, _} = Chat.send_message(alice, dm.id, "Delete message #{n}"))

    assert {:error, :not_found} = Chat.delete_conversation(eve, dm.id)
    assert {:error, :not_found} = Chat.delete_group(admin("rivera"), dm.id)

    path = ~p"/f/rivera/chat/#{dm.id}"
    assert {:ok, alice_chat, _} = live(recycle(login("rivera", "alice")), path)
    assert {:ok, bob_chat, _} = live(recycle(login("rivera", "bob")), path)

    render_click(bob_chat, "delete_conversation")
    assert Repo.get(Conversation, dm.id)
    assert has_element?(bob_chat, "button[title='Delete conversation'] .hero-trash")

    assert has_element?(
             bob_chat,
             "button[title='Delete conversation'] .sr-only",
             "Delete conversation"
           )

    assert render_click(element(bob_chat, "button", "Delete conversation")) =~
             "Esta conversación será eliminada para siempre, irreversiblemente. ¿Continuar?"

    assert has_element?(
             bob_chat,
             "dialog#delete-confirmation[aria-describedby='delete-confirmation-message']"
           )

    assert has_element?(
             bob_chat,
             "dialog#delete-confirmation[phx-hook='ModalDialog'][data-cancel-event='cancel_delete']"
           )

    render_click(element(bob_chat, "button", "Cancelar"))
    refute has_element?(bob_chat, "dialog#delete-confirmation")
    assert Repo.get(Conversation, dm.id)

    render_click(element(bob_chat, "button", "Delete conversation"))
    render_hook(bob_chat, "cancel_delete", %{})
    refute has_element?(bob_chat, "dialog#delete-confirmation")
    assert Repo.get(Conversation, dm.id)

    render_click(element(bob_chat, "button", "Delete conversation"))
    render_click(element(bob_chat, "button", "Continuar"))
    assert_patch(bob_chat, ~p"/f/rivera/chat")
    assert_patch(alice_chat, ~p"/f/rivera/chat")
    refute has_element?(alice_chat, "a", "bob")
    refute has_element?(bob_chat, "a", "alice")

    refute Repo.exists?(from m in Message, where: m.conversation_id == ^dm.id)
    refute Repo.exists?(from p in Participant, where: p.conversation_id == ^dm.id)
    refute Repo.get(Conversation, dm.id)
    assert {:error, :not_found} = Chat.send_message(alice, dm.id, "Stale chat")
    assert {:ok, [%{body: "Keep this message"}], nil} = Chat.history(bob, group.id)
  end

  test "only the creator or an admin from the group's family can delete a group" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    assert {:ok, group} = Chat.group(bob, "New group", [alice.id])
    assert {:ok, _} = Chat.send_message(alice, group.id, "Remove this message")

    assert {:ok, participant, _} =
             live(recycle(login("rivera", "alice")), ~p"/f/rivera/chat/#{group.id}")

    refute has_element?(participant, "button", "Delete group")
    assert {:error, :not_found} = Chat.delete_conversation(alice, group.id)

    assert {:ok, creator, _} =
             live(recycle(login("rivera", "bob")), ~p"/f/rivera/chat/#{group.id}")

    assert has_element?(creator, "button[title='Delete group'] .hero-trash")
    render_click(element(creator, "button", "Delete group"))
    render_click(element(creator, "button", "Continuar"))
    assert_patch(participant, ~p"/f/rivera/chat")
    refute Repo.exists?(from m in Message, where: m.conversation_id == ^group.id)

    assert {:ok, legacy} = Chat.group(alice, "Older group", [bob.id])

    Repo.update_all(from(p in Participant, where: p.conversation_id == ^legacy.id),
      set: [group_creator: false]
    )

    assert {:ok, _} = Chat.send_message(bob, legacy.id, "Private older history")
    assert {:error, :not_found} = Chat.delete_conversation(alice, legacy.id)

    params = %{action: "delete_group", conversation_id: to_string(legacy.id)}

    assert response(post(recycle(admin_session("patel")), ~p"/f/patel/admin", params), 404) =~
             "Group not available"

    admin_conn = admin_session("rivera")
    html = html_response(get(recycle(admin_conn), ~p"/f/rivera/admin"), 200)
    assert html =~ "Older group"
    refute html =~ "Private older history"

    assert redirected_to(post(recycle(admin_conn), ~p"/f/rivera/admin", params)) ==
             ~p"/f/rivera/admin"

    refute Repo.exists?(from m in Message, where: m.conversation_id == ^legacy.id)
    refute Repo.get(Conversation, legacy.id)
  end

  test "reset links expire, cannot cross families, and are consumed on use" do
    alice = approved("rivera", "alice")
    admin_conn = admin_session("rivera")
    member_conn = login("rivera", "alice") |> recycle()
    assert {:ok, view, _} = live(member_conn, ~p"/f/rivera/chat")

    previous = admin_link(admin_conn, "rivera", "reset", alice.id)
    expired = admin_link(admin_conn, "rivera", "reset", alice.id)
    assert {:error, :invalid} = Accounts.reset_password("rivera", previous, @new_password)

    Repo.update_all(from(t in MemberToken, where: t.purpose == "reset"),
      set: [expires_at: ~U[2020-01-01 00:00:00Z]]
    )

    assert {:error, :invalid} = Accounts.reset_password("rivera", expired, @new_password)

    token = admin_link(admin_conn, "rivera", "reset", alice.id)
    assert {:error, :invalid} = Accounts.reset_password("patel", token, @new_password)

    conn = post(build_conn(), ~p"/f/rivera/reset", %{token: token, password: @new_password})
    assert redirected_to(conn) == ~p"/f/rivera/login"
    assert_redirect(view, ~p"/f/rivera/login")
    assert {:error, :invalid} = Accounts.reset_password("rivera", token, @password)
    assert response(login("rivera", "alice"), 401) =~ "Sign-in failed"
    assert redirected_to(login("rivera", "alice", @new_password)) == ~p"/f/rivera/chat"
  end

  test "SQLite enforces family and conversation membership on writes" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    outsider = approved("patel", "alice")
    eve = approved("rivera", "eve")
    assert {:ok, dm} = Chat.direct(alice, bob.id)

    assert {:error, %Exqlite.Error{message: "FOREIGN KEY constraint failed"}} =
             Repo.query(
               "INSERT INTO participants (family_id, conversation_id, member_id) VALUES (?, ?, ?)",
               [alice.family_id, dm.id, outsider.id]
             )

    assert {:error, %Exqlite.Error{message: "FOREIGN KEY constraint failed"}} =
             Repo.query(
               """
               INSERT INTO messages (family_id, conversation_id, member_id, body, inserted_at, updated_at)
               VALUES (?, ?, ?, 'not a participant', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
               """,
               [alice.family_id, dm.id, eve.id]
             )
  end

  test "account menu contains the installation controls after account actions" do
    approved("rivera", "alice")
    assert {:ok, view, _} = live(recycle(login("rivera", "alice")), ~p"/f/rivera/chat")

    assert has_element?(view, "header details.dropdown button[phx-click='toggle_avatar']")

    assert has_element?(
             view,
             "header details.dropdown button[data-phx-theme='toggle']",
             "Night mode"
           )

    assert has_element?(
             view,
             "header details.dropdown button[data-phx-theme='toggle']",
             "Day mode"
           )

    assert has_element?(view, "header details.dropdown form[action='/f/rivera/logout']")
    assert has_element?(view, "header details.dropdown ul + #pwa-install[phx-update='ignore']")

    assert has_element?(
             view,
             "header details.dropdown #pwa-install + #pwa-notifications [data-push-toggle]",
             "Enable notifications"
           )

    refute has_element?(view, "section[aria-label='App settings'] #pwa-install")

    assert has_element?(
             view,
             "main > [data-push-unavailable][hidden][role='alert']",
             "Notifications are unavailable."
           )
  end

  test "avatars can be replaced and removed and are served only to approved family members" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    approved("patel", "eve")
    alice_conn = recycle(login("rivera", "alice"))
    bob_conn = recycle(login("rivera", "bob"))
    assert {:ok, view, _} = live(alice_conn, ~p"/f/rivera/chat")
    render_click(element(view, "button", "Edit avatar"))

    upload_image(view, "#avatar-form", :avatar, "avatar.png", "image/png", MediaFixtures.png())
    render_submit(form(view, "#avatar-form"))
    version = Avatars.versions(alice)[alice.id]
    assert is_binary(version)
    path = ~p"/f/rivera/media/avatars/#{alice.id}/#{version}"
    assert has_element?(view, "img[src='#{path}']")
    assert {:ok, direct} = Chat.direct(alice, bob.id)
    assert {:ok, bob_view, _} = live(bob_conn, ~p"/f/rivera/chat/#{direct.id}")
    assert has_element?(bob_view, "header [data-avatar-kind='member'] img[src='#{path}']")

    response_conn = get(put_req_header(bob_conn, "accept", "image/webp"), path)
    assert <<"RIFF", _::32, "WEBP", _::binary>> = response(response_conn, 200)
    assert get_resp_header(response_conn, "content-type") == ["image/webp"]
    assert get_resp_header(response_conn, "cache-control") == ["no-store"]
    assert get_resp_header(response_conn, "x-content-type-options") == ["nosniff"]
    assert response(get(build_conn(), path), 404)
    assert response(get(recycle(admin_session("rivera")), path), 404)
    outsider = recycle(login("patel", "eve"))
    assert response(get(outsider, ~p"/f/patel/media/avatars/#{alice.id}/#{version}"), 404)

    upload_image(
      view,
      "#avatar-form",
      :avatar,
      "replacement.heic",
      "image/heic",
      MediaFixtures.heic()
    )

    render_submit(form(view, "#avatar-form"))
    replacement = Avatars.versions(alice)[alice.id]
    refute replacement == version
    assert response(get(bob_conn, path), 404)
    new_path = ~p"/f/rivera/media/avatars/#{alice.id}/#{replacement}"
    assert response(get(bob_conn, new_path), 200)

    assert {:ok, _} = Accounts.set_status(admin("rivera"), bob.id, "suspended")
    assert response(get(bob_conn, new_path), 404)
    render_click(element(view, "button", "Remove avatar"))
    assert response(get(alice_conn, new_path), 404)
    refute Avatars.versions(alice)[alice.id]
  end

  test "photo messages follow group history permissions and are deleted with the chat" do
    alice = approved("rivera", "alice")
    bob = approved("rivera", "bob")
    eve = approved("rivera", "eve")
    outsider = approved("patel", "outsider")
    assert {:ok, group} = Chat.group(alice, "Photo group", [bob.id])
    assert {:ok, direct} = Chat.direct(alice, bob.id)

    alice_conn = recycle(login("rivera", "alice"))
    bob_conn = recycle(login("rivera", "bob"))
    path = ~p"/f/rivera/chat/#{group.id}"
    assert {:ok, sender, _} = live(alice_conn, path)
    assert {:ok, receiver, _} = live(bob_conn, path)

    composer = "#composer-#{group.id}"

    assert has_element?(
             sender,
             "#{composer} #photo-picker label.size-11 .sr-only",
             "Attach photo"
           )

    assert has_element?(
             sender,
             "#{composer} textarea#chat-body.w-full + div.justify-end #photo-picker + button.size-11[aria-label='Send'] .hero-arrow-right"
           )

    upload_image(sender, composer, :photo, "holiday.png", "image/png", MediaFixtures.png())
    assert has_element?(sender, "#{composer} progress[aria-label='Image upload progress']")
    assert has_element?(sender, "#{composer} button", "Remove selection")
    render_submit(form(sender, composer, %{body: ""}))

    assert {:ok, [%{id: photo_id, body: "", photo_width: 16, photo_height: 24}], nil} =
             Chat.history(bob, group.id)

    url = ~p"/f/rivera/media/photos/#{photo_id}"
    assert has_element?(receiver, "img[src='#{url}']")
    assert has_element?(receiver, "#unread-count-#{group.id} [aria-hidden=true]", ~r/^1$/)
    assert response(get(bob_conn, url), 200)
    assert response(get(build_conn(), url), 404)
    assert response(get(recycle(admin_session("rivera")), url), 404)

    eve_conn = recycle(login("rivera", "eve"))
    assert response(get(eve_conn, url), 404)
    assert {:ok, _} = Chat.add_group_member(alice, group.id, eve.id)
    assert response(get(eve_conn, url), 404)
    assert Chat.photo(outsider, photo_id) == nil

    upload_image(sender, composer, :photo, "cancel.png", "image/png", MediaFixtures.png())
    render_click(element(sender, "button", "Remove selection"))
    render_submit(form(sender, composer, %{body: ""}))
    assert Repo.aggregate(MessagePhoto, :count) == 1

    upload_image(sender, composer, :photo, "do-not-carry.png", "image/png", MediaFixtures.png())
    render_patch(sender, ~p"/f/rivera/chat/#{direct.id}")
    direct_composer = "#composer-#{direct.id}"
    render_submit(form(sender, direct_composer, %{body: "Text only"}))
    assert {:ok, [%{body: "Text only", photo_width: nil}], nil} = Chat.history(bob, direct.id)

    upload_image(sender, direct_composer, :photo, "photo.png", "image/png", MediaFixtures.png())
    render_submit(form(sender, direct_composer, %{body: "<script>caption</script>"}))
    assert {:ok, _, rendered} = live(bob_conn, ~p"/f/rivera/chat/#{direct.id}")
    assert rendered =~ "&lt;script&gt;caption&lt;/script&gt;"

    assert :ok = Chat.delete_conversation(alice, group.id)
    refute Repo.get(MessagePhoto, photo_id)
    assert response(get(bob_conn, url), 404)
    assert Repo.aggregate(MessagePhoto, :count) == 1
  end

  test "replies respect history boundaries, authorization, pagination and chat deletion" do
    alice = approved("rivera", "replyalice")
    bob = approved("rivera", "replybob")
    eve = approved("rivera", "replyeve")
    outsider = approved("patel", "replyoutsider")
    assert {:ok, group} = Chat.group(alice, "Replies", [bob.id])
    assert {:ok, direct} = Chat.direct(alice, bob.id)
    photo = %Redus.Image{data: "photo", width: 16, height: 24}
    assert {:ok, original} = Chat.send_photo(alice, group.id, "Private caption", photo)
    assert {:ok, other} = Chat.send_message(alice, direct.id, "Other chat")
    assert {:ok, _} = Chat.add_group_member(alice, group.id, eve.id)

    count = Repo.aggregate(Message, :count)

    for target <- [other.id, original.id, 999_999, "invalid"] do
      assert {:error, :invalid_reply} = Chat.send_message(eve, group.id, "No", target)
    end

    assert {:error, :not_found} = Chat.send_message(outsider, group.id, "No", original.id)
    assert Repo.aggregate(Message, :count) == count
    assert {:ok, reply} = Chat.send_message(bob, group.id, "Reply", original.id)
    for n <- 1..30, do: assert({:ok, _} = Chat.send_message(alice, group.id, "Later #{n}"))

    assert {:ok, _, cursor} = Chat.history(bob, group.id)
    assert cursor
    assert {:ok, older, _} = Chat.history(bob, group.id, cursor)

    assert %{
             reply: %{
               id: original_id,
               author: "replyalice",
               body: "Private caption",
               photo_width: 16
             }
           } =
             Enum.find(older, &(&1.id == reply.id))

    assert original_id == original.id

    assert {:ok, _, eve_cursor} = Chat.history(eve, group.id)
    assert {:ok, eve_older, _} = Chat.history(eve, group.id, eve_cursor)
    assert %{reply: %{unavailable: true}} = Enum.find(eve_older, &(&1.id == reply.id))
    refute inspect(eve_older) =~ "Private caption"
    assert is_nil(Chat.reply_target(eve, group.id, original.id))
    assert is_nil(Chat.photo(eve, original.id))

    assert {:ok, eve_view, _} =
             live(recycle(login("rivera", "replyeve")), ~p"/f/rivera/chat/#{group.id}")

    render_click(eve_view, "older")

    assert has_element?(
             eve_view,
             "#message-#{reply.id} [data-reply-quote]",
             "Original message unavailable"
           )

    refute render(eve_view) =~ "Private caption"
    refute has_element?(eve_view, "#message-#{reply.id} img[alt='Quoted photo']")
    render_click(eve_view, "reply", %{"message_id" => to_string(original.id)})
    refute has_element?(eve_view, "#reply-preview")

    assert :ok = Chat.delete_conversation(alice, group.id)
    refute Repo.get(Message, original.id)
    refute Repo.get(Message, reply.id)
    refute Repo.get(MessagePhoto, original.id)
  end

  test "reply controls preview, cancel and send text or photos without losing selection on error" do
    alice = approved("rivera", "replysender")
    bob = approved("rivera", "replyrecipient")
    assert {:ok, chat} = Chat.direct(alice, bob.id)
    assert {:ok, other_chat} = Chat.group(alice, "Other", [bob.id])
    assert {:ok, original} = Chat.send_message(bob, chat.id, "Original <message>")
    conn = recycle(login("rivera", "replysender"))
    assert {:ok, view, _} = live(conn, ~p"/f/rivera/chat/#{chat.id}")
    composer = "#composer-#{chat.id}"
    reply_button = "#message-#{original.id} button[aria-label='Reply to message']"

    assert has_element?(view, "#{reply_button} .hero-arrow-uturn-left")
    render_click(element(view, reply_button))
    assert has_element?(view, "#reply-preview", "Original <message>")

    assert view
           |> element("#reply-preview [data-reply-quote] p.quote-body")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.text() == "Original <message>"

    assert has_element?(view, "#reply-preview button[aria-label='Cancel reply'] .hero-x-mark")
    render_submit(form(view, composer, %{body: ""}))
    assert has_element?(view, "#reply-preview", "Original <message>")
    render_click(element(view, "#reply-preview button[aria-label='Cancel reply']"))
    refute has_element?(view, "#reply-preview")

    render_click(element(view, reply_button))
    render_submit(form(view, composer, %{body: "Text reply"}))
    refute has_element?(view, "#reply-preview")
    assert {:ok, messages, nil} = Chat.history(alice, chat.id)
    text_reply = List.last(messages)

    assert %{body: "Text reply", reply: %{id: original_id, body: "Original <message>"}} =
             text_reply

    assert original_id == original.id

    assert has_element?(
             view,
             "#message-#{text_reply.id} [data-reply-quote]",
             "Original <message>"
           )

    render_click(element(view, reply_button))
    upload_image(view, composer, :photo, "reply.png", "image/png", MediaFixtures.png())
    render_submit(form(view, composer, %{body: ""}))
    assert {:ok, messages, nil} = Chat.history(bob, chat.id)
    assert %{photo_width: 16, reply: %{id: ^original_id}} = List.last(messages)

    photo_reply = List.last(messages)

    render_click(
      element(view, "#message-#{photo_reply.id} button[aria-label='Reply to message']")
    )

    assert has_element?(view, "#reply-preview img[alt='Quoted photo']")
    render_submit(form(view, composer, %{body: "Reply to photo"}))

    assert {:ok, _, rendered} =
             live(recycle(login("rivera", "replyrecipient")), ~p"/f/rivera/chat/#{chat.id}")

    assert rendered =~ "Reply to photo"
    assert rendered =~ "Quoted photo"

    exact = String.duplicate("á", 100)
    assert {:ok, exact_message} = Chat.send_message(bob, chat.id, exact)
    assert {:ok, long_message} = Chat.send_message(bob, chat.id, exact <> "XYZ")
    render(view)

    render_click(
      element(view, "#message-#{exact_message.id} button[aria-label='Reply to message']")
    )

    assert has_element?(view, "#reply-preview [data-reply-quote] p", exact)
    refute has_element?(view, "#reply-preview [data-reply-quote] p", exact <> "…")

    render_click(
      element(view, "#message-#{long_message.id} button[aria-label='Reply to message']")
    )

    assert has_element?(view, "#reply-preview [data-reply-quote] p", exact <> "…")
    refute has_element?(view, "#reply-preview [data-reply-quote] p", "XYZ")
    render_submit(form(view, composer, %{body: "Short"}))
    assert {:ok, messages, nil} = Chat.history(alice, chat.id)
    shortened_reply = List.last(messages)
    assert has_element?(view, "#message-#{shortened_reply.id} [data-reply-quote] p", exact <> "…")
    refute has_element?(view, "#message-#{shortened_reply.id} [data-reply-quote] p", "XYZ")

    assert {:ok, multiline} = Chat.send_message(bob, chat.id, "First line\n  Second line")
    render(view)
    render_click(element(view, "#message-#{multiline.id} button[aria-label='Reply to message']"))

    assert view
           |> element("#reply-preview p.quote-body")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.text() == "First line\n  Second line"

    render_submit(form(view, composer, %{body: "Multiline reply"}))
    assert {:ok, messages, nil} = Chat.history(alice, chat.id)
    multiline_reply = List.last(messages)

    assert view
           |> element("#message-#{multiline_reply.id} .reply-width-sizer p")
           |> render()
           |> LazyHTML.from_fragment()
           |> LazyHTML.text() == "First line\n  Second line"

    render_click(element(view, reply_button))
    render_patch(view, ~p"/f/rivera/chat/#{other_chat.id}")
    refute has_element?(view, "#reply-preview")
  end

  defp upload_image(view, form, kind, name, type, content) do
    upload = file_input(view, form, kind, [%{name: name, type: type, content: content}])
    render_upload(upload, name)
  end

  defp admin(slug) do
    assert {:ok, token} = Accounts.admin_login(Accounts.family(slug), @email, @password)
    Accounts.admin_from_session(slug, token)
  end

  defp admin_session(slug) do
    client = %{build_conn() | remote_ip: {0, 0, 0, 0, 0, 0, 0, :erlang.phash2(self(), 65_536)}}
    conn = post(client, ~p"/f/#{slug}/admin/login", %{email: @email, password: @password})
    assert redirected_to(conn) == ~p"/f/#{slug}/admin"
    conn
  end

  defp login(slug, username, password \\ @password) do
    client = %{
      build_conn()
      | remote_ip: {0, 0, 0, 0, 0, 0, 0, :erlang.phash2({slug, username}, 65_536)}
    }

    post(client, ~p"/f/#{slug}/login", %{username: username, password: password})
  end

  defp admin_link(conn, slug, action, id \\ "") do
    conn = post(recycle(conn), ~p"/f/#{slug}/admin", %{action: action, member_id: to_string(id)})
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert get_resp_header(conn, "referrer-policy") == ["no-referrer"]
    [_, token] = Regex.run(~r/value="[^"]+#([A-Za-z0-9_-]{43})"/, html_response(conn, 200))
    token
  end

  defp set_status(conn, slug, id, status) do
    post(recycle(conn), ~p"/f/#{slug}/admin", %{action: status, member_id: to_string(id)})
  end

  defp approved(slug, username) do
    admin = admin(slug)
    token = Accounts.rotate_invite(admin, :rotate)
    assert {:ok, member} = Accounts.register(slug, token, username, @password)
    assert {:ok, member} = Accounts.set_status(admin, member.id, "approved")
    member
  end
end
