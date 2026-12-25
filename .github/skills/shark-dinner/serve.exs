unless Mix.env() == :dev, do: raise("This server only runs in development.")

[database, port] = System.argv()
database = Path.expand(database)
{port, ""} = Integer.parse(port)

unless File.regular?(database) and port in 1..65_535 do
  raise "Provide an existing demo database and a valid port."
end

if database == Path.expand("data/redus_dev.sqlite3") do
  raise "Use the normal server for the existing development database."
end

repo = Application.fetch_env!(:redus, Redus.Repo)
Application.put_env(:redus, Redus.Repo, Keyword.put(repo, :database, database))
endpoint = Application.fetch_env!(:redus, RedusWeb.Endpoint)

Application.put_env(
  :redus,
  RedusWeb.Endpoint,
  Keyword.merge(endpoint, server: true, http: [ip: {127, 0, 0, 1}, port: port], watchers: [])
)

{:ok, _} = Application.ensure_all_started(:redus)
Process.sleep(:infinity)
