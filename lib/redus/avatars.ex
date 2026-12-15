defmodule Redus.Avatars do
  import Ecto.Query

  alias Redus.{Image, Member, MemberAvatar, Repo}

  def topic(family_id), do: "family:#{family_id}:avatars"

  def versions(%Member{family_id: family_id}) do
    Repo.all(
      from a in MemberAvatar,
        join: m in assoc(a, :member),
        where: m.family_id == ^family_id,
        select: {a.member_id, a.version}
    )
    |> Map.new()
  end

  def get(%Member{id: viewer_id, family_id: family_id}, id, version) do
    Repo.one(
      from a in MemberAvatar,
        join: m in assoc(a, :member),
        join: viewer in Member,
        on:
          viewer.id == ^viewer_id and viewer.family_id == m.family_id and
            viewer.status == "approved",
        where: m.family_id == ^family_id and m.id == ^id and a.version == ^version,
        select: a.data
    )
  end

  def replace(%Member{} = member, %Image{data: data}) do
    write_avatar(member, fn ->
      version = :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)

      Repo.insert!(%MemberAvatar{member_id: member.id, version: version, data: data},
        conflict_target: :member_id,
        on_conflict: {:replace, [:version, :data]},
        log: false
      )
    end)
  end

  def remove(%Member{} = member) do
    write_avatar(member, fn ->
      Repo.delete_all(from a in MemberAvatar, where: a.member_id == ^member.id)
    end)
  end

  defp write_avatar(%Member{id: id, family_id: family_id}, change) do
    result =
      Repo.write_transaction(fn ->
        unless Repo.exists?(
                 from m in Member,
                   where: m.id == ^id and m.family_id == ^family_id and m.status == "approved"
               ) do
          Repo.rollback(:not_found)
        end

        change.()
        :ok
      end)

    if result == {:ok, :ok} do
      Phoenix.PubSub.broadcast(Redus.PubSub, topic(family_id), :avatars_updated)
      :ok
    else
      result
    end
  end
end
