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
