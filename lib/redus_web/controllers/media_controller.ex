defmodule RedusWeb.MediaController do
  use RedusWeb, :controller

  alias Redus.{Accounts, Avatars, Chat}

  def avatar(conn, %{"member_id" => id, "version" => version}) do
    serve(conn, id, &Avatars.get(&1, &2, version))
  end

  def photo(conn, %{"message_id" => id}), do: serve(conn, id, &Chat.photo/2)

  defp serve(conn, id, fetch) do
    with true <- byte_size(id) <= 19,
         {id, ""} when id in 1..9_223_372_036_854_775_807 <- Integer.parse(id),
         %Redus.Member{} = member <-
           Accounts.member_from_session(
             conn.path_params["family_slug"],
             get_session(conn, :member_token)
           ),
         data when is_binary(data) <- fetch.(member, id) do
      conn |> put_resp_content_type("image/webp", nil) |> send_resp(:ok, data)
    else
      _ -> send_resp(conn, :not_found, "Image not found")
    end
  end
end
