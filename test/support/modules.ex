defmodule ExpertPhoenix.Test.Web.PageController do
  @moduledoc false

  use Phoenix.Controller, formats: []

  def index(conn, _params), do: text(conn, "index")
  def show(conn, _params), do: text(conn, "show")
end

defmodule ExpertPhoenix.Test.Web.Admin.UserController do
  @moduledoc false

  use Phoenix.Controller, formats: []

  def index(conn, _params), do: text(conn, "index")
end

defmodule ExpertPhoenix.Test.Web.DashboardLive do
  @moduledoc false

  use Phoenix.LiveView

  def render(assigns), do: ~H"<p>Dashboard</p>"
end

defmodule ExpertPhoenix.Test.Web.DashboardComponent do
  @moduledoc false

  use Phoenix.LiveComponent

  def render(assigns), do: ~H"<p>Dashboard</p>"
end

defmodule ExpertPhoenix.Test.Web.HealthPlug do
  @moduledoc false

  def init(options), do: options
  def call(conn, _options), do: conn
end

defmodule ExpertPhoenix.Test.SiteRouter do
  @moduledoc false

  use Phoenix.Router

  get "/pages/:id/comments/:comment_id", ExpertPhoenix.Test.Web.PageController, :show
  get "/files/*path", ExpertPhoenix.Test.Web.PageController, :show
  get "/sites/new", ExpertPhoenix.Test.Web.PageController, :index
  post("/sites/:id", ExpertPhoenix.Test.Web.PageController, :index)
  get "/sites/:id", ExpertPhoenix.Test.Web.PageController, :show
  get "/people/by-:name", ExpertPhoenix.Test.Web.PageController, :show

  # The route of `live "/live"` in LiveView 0.20.
  get("/live", Phoenix.LiveView.Plug, :index,
    metadata: %{phoenix_live_view: {ExpertPhoenix.Test.Web.DashboardLive, :index, [], %{}}}
  )
end
