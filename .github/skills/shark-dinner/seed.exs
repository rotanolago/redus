defmodule SharkDinner do
  import Ecto.Query
  alias Redus.{Accounts, Avatars, Chat, Image, Member, Repo}

  @roster [
    {"Baby_Shark", "BS", "#d8ebff", "1F988"},
    {"Mama_Shark", "MS", "#f7dce9", "1F988"},
    {"Papa_Shark", "PS", "#d8f0eb", "1F988"},
    {"Grandma_Shark", "GS", "#e5def7", "1F988"},
    {"Finn_Fish", "FF", "#ffedc5", "1F41F"},
    {"Coral_Fish", "CF", "#ffe1d2", "1F420"},
    {"Pip_Puffer", "PP", "#e9efcf", "1F421"},
    {"Daisy_Dolphin", "DD", "#d7eef5", "1F42C"}
  ]

  @chats [
    {:group, "Shark Family Dinner", ~w(Mama_Shark Papa_Shark Baby_Shark Grandma_Shark),
     [
       {"Mama_Shark", "Dinner at the reef at seven. What shall we cook?"},
       {"Baby_Shark", "Can we have seaweed noodles?"},
       {"Papa_Shark", "Yes, with roasted kelp and lemon dressing."},
       {"Grandma_Shark", "I will bring my coral-shaped bread."},
       {"Baby_Shark", "I can set the table!"},
       {"Mama_Shark", "Eight places, please. Our neighbors are joining us."},
       {"Papa_Shark", "I will check everyone's food preferences."},
       {"Grandma_Shark", "Save a little room for mango pudding."},
       {"Baby_Shark", "Dessert is my favorite part of planning."},
       {"Mama_Shark", "Then you can help Grandma with the bowls."}
     ]},
    {:group, "Reef Shopping List", ~w(Papa_Shark Finn_Fish Coral_Fish Pip_Puffer),
     [
       {"Papa_Shark", "We need noodles, kelp, lemons, and mangoes."},
       {"Finn_Fish", "I am near the market. I can get the noodles."},
       {"Coral_Fish", "I will bring ripe mangoes."},
       {"Pip_Puffer", "Please keep my portion mild."},
       {"Papa_Shark", "Of course. We will serve the spicy sauce separately."},
       {"Finn_Fish", "The noodles are packed. Anything else?"},
       {"Coral_Fish", "A bunch of fresh mint for dessert."},
       {"Papa_Shark", "Great. See you at the reef!"}
     ]},
    {:group, "Table and Decorations", ~w(Baby_Shark Grandma_Shark Daisy_Dolphin),
     [
       {"Baby_Shark", "Should we use blue plates or green plates?"},
       {"Daisy_Dolphin", "Blue plates with the green napkins would look lovely."},
       {"Grandma_Shark", "I have a little lantern for the middle of the table."},
       {"Baby_Shark", "I made name cards for everyone."},
       {"Daisy_Dolphin", "I will bring flowers and help arrange the chairs."},
       {"Grandma_Shark", "Leave space for the bread basket."}
     ]},
    {:direct, "Baby_Shark", "Mama_Shark",
     [
       {"Baby_Shark", "May I invite Daisy to help set up?"},
       {"Mama_Shark", "Absolutely. Ask her to come a little early."},
       {"Baby_Shark", "Do I need to wash the plates first?"},
       {"Mama_Shark", "Yes, and dry them carefully. Thank you for helping."},
       {"Baby_Shark", "All done. The table looks great!"}
     ]},
    {:direct, "Papa_Shark", "Grandma_Shark",
     [
       {"Papa_Shark", "Do you need help carrying the bread?"},
       {"Grandma_Shark", "Yes, please. The basket is quite full."},
       {"Papa_Shark", "I will come by at six."},
       {"Grandma_Shark", "Perfect. We can bring the pudding together too."}
     ]},
    {:direct, "Baby_Shark", "Daisy_Dolphin",
     [
       {"Baby_Shark", "Can you help me decorate before dinner?"},
       {"Daisy_Dolphin", "Yes! I will bring some flowers."},
       {"Baby_Shark", "Your name card has a little wave on it."},
       {"Daisy_Dolphin", "That sounds wonderful. See you soon."}
     ]}
  ]

  def run do
    unless Mix.env() == :dev, do: raise("Only run this demo in development.")
    [database, credentials] = Enum.map(System.argv(), &Path.expand/1)

    if database == Path.expand("data/redus_dev.sqlite3") or database == credentials do
      raise "Use two separate new paths, not the live development database."
    end

    for path <- [database, credentials] do
      if File.exists?(path) or File.exists?(path <> "-wal"), do: raise("Target exists: #{path}")
    end

    avatars =
      Map.new(@roster, fn {name, initials, color, code} ->
        {name, avatar(initials, color, code)}
      end)

    for path <- [database, credentials] do
      {:ok, file} = File.open(path, [:write, :exclusive])
      File.chmod!(path, 0o600)
      File.close(file)
    end

    repo = Application.fetch_env!(:redus, Repo)
    Application.put_env(:redus, Repo, Keyword.put(repo, :database, database))
    endpoint = Application.fetch_env!(:redus, RedusWeb.Endpoint)
    Application.put_env(:redus, RedusWeb.Endpoint, Keyword.put(endpoint, :server, false))
    Logger.configure(level: :warning)
    {:ok, _} = Application.ensure_all_started(:redus)
    Ecto.Migrator.run(Repo, "priv/repo/migrations", :up, all: true)
    password = Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)

    File.write!(
      credentials,
      "Family: sharks\nMember: Baby_Shark\nPassword: #{password}\nAdmin: admin@sharks.example\n"
    )

    {:ok, :ok} = Accounts.provision("sharks", "Shark Family", "admin@sharks.example", password)
    family = Accounts.family("sharks")

    members =
      Map.new(@roster, fn {name, _, _, _} ->
        member =
          Repo.insert!(%Member{
            family_id: family.id,
            username: name,
            password_hash: Bcrypt.hash_pwd_salt(password),
            status: "approved"
          })

        :ok = Avatars.replace(member, Map.fetch!(avatars, name))
        {name, member}
      end)

    Enum.each(@chats, fn chat ->
      {conversation, messages} =
        case chat do
          {:group, title, [creator | others], messages} ->
            {:ok, c} =
              Chat.group(
                Map.fetch!(members, creator),
                title,
                Enum.map(others, &Map.fetch!(members, &1).id)
              )

            {c, messages}

          {:direct, first, second, messages} ->
            {:ok, c} = Chat.direct(Map.fetch!(members, first), Map.fetch!(members, second).id)
            {c, messages}
        end

      if length(messages) > 20, do: raise("Conversation exceeds 20 messages.")
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Enum.with_index(messages)
      |> Enum.each(fn {{name, body}, index} ->
        {:ok, message} = Chat.send_message(Map.fetch!(members, name), conversation.id, body)
        at = DateTime.add(now, -90 * (length(messages) - index), :second)

        Repo.update_all(from(m in Redus.Message, where: m.id == ^message.id),
          set: [inserted_at: at, updated_at: at]
        )
      end)
    end)

    {:ok, token} = Accounts.member_login(family, "Baby_Shark", password)
    Accounts.logout_member(token)
    :ok = Application.stop(:redus)
    {"0|" <> _, 0} = System.cmd("sqlite3", [database, "PRAGMA wal_checkpoint(TRUNCATE);"])

    IO.puts(
      "Demo: #{database}\nCredentials: #{credentials}\n8 members, 3 groups, 3 direct chats."
    )
  end

  defp avatar(initials, color, code) do
    url = "https://raw.githubusercontent.com/hfg-gmuend/openmoji/master/color/svg/#{code}.svg"

    {svg, 0} =
      System.cmd(
        "curl",
        ["--fail", "--location", "--silent", "--show-error", "--max-time", "30", url]
      )

    unless String.starts_with?(svg, "<svg"), do: raise("Invalid OpenMoji artwork.")
    svg = String.replace(svg, "<svg ", "<svg width=\"72\" height=\"72\" ", global: false)

    dir =
      Path.join(
        System.tmp_dir!(),
        "redus-shark-#{Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)}"
      )

    File.mkdir!(dir)
    File.chmod!(dir, 0o700)
    source = Path.join(dir, "avatar.svg")
    target = Path.join(dir, "avatar.webp")

    try do
      File.write!(source, """
      <svg xmlns="http://www.w3.org/2000/svg" width="256" height="256">
      <rect width="256" height="256" fill="#{color}"/>
      <g transform="translate(18 4) scale(3)">#{svg}</g>
      <text x="128" y="239" text-anchor="middle" fill="#223344" font-family="sans-serif" font-size="24" font-weight="700">#{initials}</text>
      </svg>
      """)

      {_, 0} = System.cmd("vips", ["copy", source, target], stderr_to_stdout: true)
      %Image{data: File.read!(target), width: 256, height: 256}
    after
      File.rm(source)
      File.rm(target)
      File.rmdir(dir)
    end
  end
end

SharkDinner.run()
