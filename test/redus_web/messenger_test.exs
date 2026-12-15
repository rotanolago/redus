defmodule RedusWeb.MessengerTest do
  use RedusWeb.ConnCase

  import Phoenix.LiveViewTest
  alias Redus.{Accounts, Chat, MemberToken, Repo}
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

    assert {:ok, _} = Accounts.set_status(admin("rivera"), bob.id, "suspended")
    assert_redirect(receiver, ~p"/f/rivera/login")
    assert {:error, {:redirect, %{to: "/f/rivera/login"}}} = live(bob_conn, path)
    assert {:error, :not_found} = Chat.send_message(bob, dm.id, "still suspended")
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

  defp admin(slug) do
    assert {:ok, token} = Accounts.admin_login(Accounts.family(slug), @email, @password)
    Accounts.admin_from_session(slug, token)
  end

  defp admin_session(slug) do
    conn = post(build_conn(), ~p"/f/#{slug}/admin/login", %{email: @email, password: @password})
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
