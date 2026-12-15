defmodule RedusWeb.Router do
  use RedusWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {RedusWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"referrer-policy" => "no-referrer"}
    plug :no_store
  end

  scope "/", RedusWeb do
    pipe_through :browser

    get "/", AccessController, :home

    scope "/f/:family_slug" do
      get "/login", AccessController, :member_form
      post "/login", AccessController, :member_login
      post "/logout", AccessController, :member_logout
      get "/join", AccessController, :join_form
      post "/join", AccessController, :join
      get "/reset", AccessController, :reset_form
      post "/reset", AccessController, :reset

      get "/admin/login", AccessController, :admin_form
      post "/admin/login", AccessController, :admin_login
      post "/admin/logout", AccessController, :admin_logout
      get "/admin", AccessController, :panel
      post "/admin", AccessController, :admin_action

      live "/chat", ChatLive, :index
      live "/chat/:conversation_id", ChatLive, :show
    end
  end

  defp no_store(conn, _), do: put_resp_header(conn, "cache-control", "no-store")
end
