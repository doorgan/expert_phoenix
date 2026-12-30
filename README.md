# ExpertPhoenix

Phoenix router support for [Expert](https://github.com/expert-lsp/expert), the
Elixir language server. It describes routes with semantic metadata, which Expert
reads from your compiled dependencies.

> [!IMPORTANT]
>
> ExpertPhoenix needs a version of Expert with semantic metadata, which is not
> released yet. Use a [nightly build](https://github.com/expert-lsp/expert#nightly-builds)
> until then.

## Installation

Add `expert_phoenix` to the dependencies of your project:

```elixir
defp deps do
  [
    {:expert_phoenix, github: "doorgan/expert_phoenix", only: :test, runtime: false}
  ]
end
```

Expert compiles projects in the `:test` environment, so the dependency is only
needed there.

## Features

The examples use this router:

```elixir
defmodule MyAppWeb.Router do
  use MyAppWeb, :router

  scope "/", MyAppWeb do
    get "/", PageController, :index
    live "/dashboard", DashboardLive

    scope "/admin", Admin do
      resources "/users", UserController, only: [:index, :show]
    end
  end
end
```

### Completion

Modules complete relative to the scopes around the route. `|` is the cursor.

| Code | Completions |
|---|---|
| `get "/", Pa\|, :index` | controllers, such as `PageController` |
| `get "/", PageController, \|` | the actions of the controller, such as `:index` |
| `live "/dashboard", \|` | LiveViews, such as `DashboardLive` |
| `forward "/health", \|` | module plugs |
| `resources "/users", \|` | controllers, such as `UserController` |
| `resources "/users", UserController, \|` | options, such as `only:` and `except:` |
| `resources "/users", UserController, only: [\|]` | `:index`, `:show` and the other resource actions |

Expert matches calls by their number of arguments, so the controllers of `get`
and the other verbs complete once the route has an action.

### Verified routes

Paths complete, hover and resolve in `~p` sigils, with the routes of the routers
in your project. In templates, this needs
[ExpertHeex](https://github.com/doorgan/expert_heex).

| Code | Completions |
|---|---|
| `~p"/admin/\|"` | `/admin/users`, `/admin/users/:id` |
| `~p"/admin/users/\|"` | `/admin/users/:id`, inserted as `/admin/users/#{id}` |

Hover on `~p"/admin/users/#{user}"` shows the routes of the path, such as
`GET /admin/users/:id MyAppWeb.Admin.UserController.show/2`, and the documentation
of the action. Go to definition opens the action or the LiveView of the `GET`
route.

The `:path_prefixes` option and the paths of static files are not supported.

### Actions

Hover and go to definition work on the actions of a route. In the router above,
`:index` in the `get` route is `MyAppWeb.PageController.index/2`.

### References

The references of a controller, LiveView or plug include its routes. The
references of an action include the routes that name it, such as the `get` route
for `MyAppWeb.PageController.index/2`. The actions that `resources` generates are
not included.

The references of an action or LiveView also include the `~p` paths of its `GET`
route, in code and in templates. For example, the references of
`MyAppWeb.Admin.UserController.show/2` include `~p"/admin/users/#{user}"`.

## License

ExpertPhoenix is released under the Apache License 2.0. See [LICENSE](LICENSE).
