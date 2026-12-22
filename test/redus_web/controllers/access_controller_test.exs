defmodule RedusWeb.AccessControllerTest do
  use RedusWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "Private family messaging"
  end

  test "member logins persist for a week across browser restarts and logout revokes access" do
    alias Redus.Accounts

    password = "test-password-123"
    {:ok, :ok} = Accounts.provision("rivera", "Rivera", "admin@example.test", password)
    family = Accounts.family("rivera")
    {:ok, token} = Accounts.admin_login(family, "admin@example.test", password)
    admin = Accounts.admin_from_session("rivera", token)
    invite = Accounts.rotate_invite(admin, :rotate)
    {:ok, member} = Accounts.register("rivera", invite, "alice", password)
    {:ok, _} = Accounts.set_status(admin, member.id, "approved")

    conn =
      post(build_conn(), "/f/rivera/login", %{username: "alice", password: password})

    assert redirected_to(conn) == "/f/rivera/chat"
    assert conn.resp_cookies["_redus_key"].max_age == 604_800
    assert redirected_to(conn |> recycle() |> get("/")) == "/f/rivera/chat"

    saved_session = recycle(conn)
    conn |> recycle() |> post("/f/rivera/logout")
    assert html_response(get(saved_session, "/"), 200) =~ "Sign in"
  end
end
