defmodule PaperForge.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      PaperForge.Runtime.CSSCache,
      PaperForge.PerformanceCache,
      PaperForge.Declarative.Cache
    ]

    Supervisor.start_link(children, strategy: :one_for_one, name: PaperForge.Supervisor)
  end
end
