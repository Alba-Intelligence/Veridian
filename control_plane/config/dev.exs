import Config

# The VeridianWorker package in this checkout (the path is set here, at compile
# time, only for development; releases set VERIDIAN_JULIA_PROJECT at run time).
config :veridian, :worker, julia_project: Path.expand("../../julia/VeridianWorker", __DIR__)
