defmodule RedusWeb.AccessControllerTest do
  use RedusWeb.ConnCase

  test "GET /", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert html_response(conn, 200) =~ "Private family messaging"
  end
end
