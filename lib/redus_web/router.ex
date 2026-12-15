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

  pipeline :private_media do
    plug :fetch_session
    plug :put_secure_browser_headers, %{"referrer-policy" => "no-referrer"}
    plug :no_store
  end

  pipeline :push_browser do
    plug :accepts, ["json"]
    plug :fetch_session
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :no_store
  end

  get "/sw.js", RedusWeb.PWAController, :worker

  scope "/f/:family_slug", RedusWeb do
    pipe_through :push_browser
    post "/push", PWAController, :push
  end

  scope "/f/:family_slug/media", RedusWeb do
    pipe_through :private_media

    get "/avatars/:member_id/:version", MediaController, :avatar
    get "/photos/:message_id", MediaController, :photo
  end

  scope "/", RedusWeb do
    pipe_through :browser

    get "/", AccessController, :home
    post "/login", AccessController, :home_login
    get "/request-password-reset", AccessController, :request_reset_form
    post "/request-password-reset", AccessController, :request_reset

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
