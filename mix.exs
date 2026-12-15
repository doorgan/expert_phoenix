defmodule ExpertPhoenix.MixProject do
  use Mix.Project

  def project do
    [
      app: :expert_phoenix,
      version: "0.1.0",
      elixir: "~> 1.16",
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: [
        {:phoenix, "~> 1.8", only: :test},
        {:phoenix_live_view, "~> 1.1", only: :test}
      ]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]
end
