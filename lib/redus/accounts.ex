defmodule Redus.Accounts do
  import Ecto.Query
  import Ecto.Changeset

  alias Redus.{Admin, AdminSession, Family, Member, MemberToken, Repo}

  @session_seconds 7 * 24 * 60 * 60
  @reset_seconds 30 * 60
  @reset_eligible_statuses ~w(approved pending suspended)

  def family(slug), do: Repo.get_by(Family, slug: slug)

  def provision(slug, name, email, password) do
    with :ok <- validate_family(slug, name),
         :ok <- validate_email(email),
         :ok <- validate_password(password) do
      hash = Bcrypt.hash_pwd_salt(password)

      Repo.write_transaction(fn ->
        Repo.insert!(%Family{slug: slug, name: name},
          on_conflict: :nothing,
          conflict_target: :slug
        )

        %{id: family_id} = family(slug)
        email = String.downcase(email)

        admin =
          case Repo.one(admin_email(family_id, email)) do
            nil -> Repo.insert!(%Admin{family_id: family_id, email: email, password_hash: hash})
            admin -> Repo.update!(change(admin, password_hash: hash))
          end

        Repo.delete_all(from s in AdminSession, where: s.admin_id == ^admin.id)
        :ok
      end)
    end
  end

  def register(slug, invite, username, password) do
    with {:ok, invite_digest} <- token_digest(invite),
         :ok <- validate_username(username),
         :ok <- validate_password(password),
         %Family{id: family_id, invite_digest: ^invite_digest} <- family(slug) do
      hash = Bcrypt.hash_pwd_salt(password)

      Repo.write_transaction(fn ->
        case Repo.get(Family, family_id) do
          %Family{invite_digest: ^invite_digest} ->
            %Member{family_id: family_id, username: username, password_hash: hash}
            |> change()
            |> unique_constraint(:username, name: :members_family_username)
            |> Repo.insert()
            |> unwrap()

          _ ->
            Repo.rollback(:invalid)
        end
      end)
    else
      _ -> {:error, :invalid}
    end
  end

  def member_login(%Family{id: family_id}, username, password) do
    member =
      if validate_username(username) == :ok do
        Repo.one(
          from m in Member,
            where:
              m.family_id == ^family_id and
                fragment("lower(?)", m.username) == ^String.downcase(username)
        )
      end

    if valid_credentials?(member, password) do
      Repo.write_transaction(fn ->
        case member(family_id, member.id) do
          %Member{status: "approved", password_hash: hash} when hash == member.password_hash ->
            issue_member_token(member.id, "session", @session_seconds)

          _ ->
            Repo.rollback(:invalid)
        end
      end)
    else
      {:error, :invalid}
    end
  end

  def member_login(nil, _username, password), do: invalid_credentials(password)

  def admin_login(%Family{id: family_id}, email, password) do
    admin =
      if validate_email(email) == :ok,
        do: Repo.one(admin_email(family_id, String.downcase(email)))

    if valid_credentials?(admin, password) do
      Repo.write_transaction(fn ->
        case Repo.get(Admin, admin.id) do
          %Admin{password_hash: hash} when hash == admin.password_hash ->
            {token, digest} = new_token()

            Repo.insert!(%AdminSession{
              admin_id: admin.id,
              digest: digest,
              expires_at: expires_in(@session_seconds)
            })

            token

          _ ->
            Repo.rollback(:invalid)
        end
      end)
    else
      {:error, :invalid}
    end
  end

  def admin_login(nil, _email, password), do: invalid_credentials(password)

  def member_from_session(slug, token) do
    with {:ok, digest} <- token_digest(token) do
      Repo.one(
        from [_token, member, family] in member_session(digest),
          where: family.slug == ^slug,
          select: member
      )
    else
      _ -> nil
    end
  end

  def member_session_family(token) do
    with {:ok, digest} <- token_digest(token) do
      Repo.one(from [_token, _member, family] in member_session(digest), select: family.slug)
    else
      _ -> nil
    end
  end

  def member_session_id(slug, token) do
    with {:ok, digest} <- token_digest(token) do
      Repo.one(
        from [token, _member, family] in member_session(digest),
          where: family.slug == ^slug,
          select: token.id
      )
    else
      _ -> nil
    end
  end

  defp member_session(digest) do
    from token in MemberToken,
      join: member in assoc(token, :member),
      join: family in assoc(member, :family),
      where: member.status == "approved",
      where: token.digest == ^digest and token.purpose == "session" and token.expires_at > ^now()
  end

  def admin_from_session(slug, token) do
    with {:ok, digest} <- token_digest(token) do
      Repo.one(
        from s in AdminSession,
          join: a in assoc(s, :admin),
          join: f in assoc(a, :family),
          where: f.slug == ^slug and s.digest == ^digest and s.expires_at > ^now(),
          select: a
      )
    else
      _ -> nil
    end
  end

  def logout_member(token) do
    with {:ok, digest} <- token_digest(token) do
      Repo.delete_all(
        from t in MemberToken, where: t.digest == ^digest and t.purpose == "session"
      )

      Phoenix.PubSub.broadcast(Redus.PubSub, session_topic(token), :session_revoked)
    end
  end

  def logout_admin(token) do
    with {:ok, digest} <- token_digest(token) do
      Repo.delete_all(from s in AdminSession, where: s.digest == ^digest)
    end
  end

  def session_topic(token), do: "session:" <> Base.url_encode64(digest(token), padding: false)
  def member_topic(id), do: "member:#{id}:authorization"

  def list_members(%Admin{family_id: family_id}) do
    Repo.all(from m in Member, where: m.family_id == ^family_id, order_by: [asc: m.username])
  end

  def rotate_invite(%Admin{family_id: family_id}, action) when action in [:rotate, :revoke] do
    {token, digest} = if action == :rotate, do: new_token(), else: {nil, nil}

    {_count, nil} =
      Repo.update_all(from(f in Family, where: f.id == ^family_id), set: [invite_digest: digest])

    token
  end

  def set_status(%Admin{family_id: family_id}, member_id, status) do
    result =
      Repo.write_transaction(fn ->
        case {member(family_id, member_id), status} do
          {%Member{status: old} = member, "approved"} when old in ["pending", "suspended"] ->
            Repo.update!(change(member, status: status))

          {%Member{status: "pending"} = member, "rejected"} ->
            Repo.update!(change(member, status: status, reset_requested_at: nil))

          {%Member{status: "approved"} = member, "suspended"} ->
            Repo.update!(change(member, status: status))
            delete_tokens(member.id, "session")
            member

          _ ->
            Repo.rollback(:invalid)
        end
      end)

    if status == "suspended", do: notify_revocation(result)
    result
  end

  def request_reset(slug, username) do
    if :ok == validate_username(username) do
      family_ids = from f in Family, where: f.slug == ^slug, select: f.id

      request =
        from m in Member,
          where: m.family_id in subquery(family_ids),
          where: fragment("lower(?)", m.username) == ^String.downcase(username),
          where: m.status in @reset_eligible_statuses and is_nil(m.reset_requested_at)

      Repo.update_all(request, set: [reset_requested_at: now()])
    end

    :ok
  end

  def dismiss_reset_request(%Admin{family_id: family_id}, member_id) do
    request =
      from m in Member,
        where: m.family_id == ^family_id and m.id == ^member_id,
        where: not is_nil(m.reset_requested_at)

    case Repo.update_all(request, set: [reset_requested_at: nil]) do
      {1, _} -> :ok
      {0, _} -> {:error, :not_found}
    end
  end

  def issue_reset(%Admin{family_id: family_id}, member_id) do
    Repo.write_transaction(fn ->
      case member(family_id, member_id) do
        %Member{id: id, status: status} = member when status in @reset_eligible_statuses ->
          delete_tokens(id, "reset")
          Repo.update!(change(member, reset_requested_at: nil))
          issue_member_token(id, "reset", @reset_seconds)

        _ ->
          Repo.rollback(:invalid)
      end
    end)
  end

  def reset_password(slug, raw_token, password) do
    with {:ok, digest} <- token_digest(raw_token),
         :ok <- validate_password(password),
         %Family{id: family_id} <- family(slug),
         id when is_integer(id) <- Repo.one(reset_grant(family_id, digest)) do
      hash = Bcrypt.hash_pwd_salt(password)

      result =
        Repo.write_transaction(fn ->
          with %Member{} = member <- member(family_id, id),
               ^id <- Repo.one(reset_grant(family_id, digest)) do
            delete_tokens(id, "reset")
            delete_tokens(id, "session")
            Repo.update!(change(member, password_hash: hash, reset_requested_at: nil))
          else
            _ -> Repo.rollback(:invalid)
          end
        end)

      notify_revocation(result)
      result
    else
      _ -> {:error, :invalid}
    end
  end

  defp member(family_id, id), do: Repo.get_by(Member, family_id: family_id, id: id)

  defp reset_grant(family_id, digest) do
    from t in MemberToken,
      join: m in assoc(t, :member),
      where: m.family_id == ^family_id and t.purpose == "reset",
      where: t.digest == ^digest and t.expires_at > ^now(),
      select: m.id
  end

  defp notify_revocation({:ok, %Member{id: id}}) do
    Phoenix.PubSub.broadcast(Redus.PubSub, member_topic(id), :session_revoked)
  end

  defp notify_revocation(_), do: :ok

  defp admin_email(family_id, email) do
    from a in Admin, where: a.family_id == ^family_id and fragment("lower(?)", a.email) == ^email
  end

  defp delete_tokens(id, purpose) do
    Repo.delete_all(from t in MemberToken, where: t.member_id == ^id and t.purpose == ^purpose)
  end

  defp issue_member_token(id, purpose, seconds) do
    {token, digest} = new_token()

    Repo.insert!(%MemberToken{
      member_id: id,
      digest: digest,
      purpose: purpose,
      expires_at: expires_in(seconds)
    })

    token
  end

  defp new_token do
    token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    {token, digest(token)}
  end

  defp token_digest(token) when is_binary(token) and byte_size(token) == 43,
    do: {:ok, digest(token)}

  defp token_digest(_), do: {:error, :invalid}
  defp digest(token), do: :crypto.hash(:sha256, token)
  defp now, do: DateTime.utc_now(:second)
  defp expires_in(seconds), do: DateTime.add(now(), seconds)

  defp valid_credentials?(%{password_hash: hash}, password) do
    if validate_password(password) == :ok,
      do: Bcrypt.verify_pass(password, hash),
      else: Bcrypt.no_user_verify()
  end

  defp valid_credentials?(nil, _password), do: Bcrypt.no_user_verify()

  defp invalid_credentials(password) do
    valid_credentials?(nil, password)
    {:error, :invalid}
  end

  defp validate_password(value) when is_binary(value) and byte_size(value) in 12..72 do
    if String.valid?(value) and not String.contains?(value, <<0>>),
      do: :ok,
      else: {:error, :invalid_password}
  end

  defp validate_password(_), do: {:error, :invalid_password}

  defp validate_username(value) when is_binary(value) and byte_size(value) in 3..32 do
    if Regex.match?(~r/\A[A-Za-z0-9_]+\z/, value), do: :ok, else: {:error, :invalid_username}
  end

  defp validate_username(_), do: {:error, :invalid_username}

  defp validate_email(value) when is_binary(value) and byte_size(value) in 3..254 do
    if Regex.match?(~r/\A[^\s@[:cntrl:]]+@[^\s@[:cntrl:]]+\z/, value),
      do: :ok,
      else: {:error, :invalid_email}
  end

  defp validate_email(_), do: {:error, :invalid_email}

  defp validate_family(slug, name)
       when is_binary(slug) and is_binary(name) and byte_size(name) in 1..100 do
    if Regex.match?(~r/\A[a-z0-9][a-z0-9-]{1,39}\z/, slug) and not String.contains?(name, <<0>>) do
      :ok
    else
      {:error, :invalid_family}
    end
  end

  defp validate_family(_, _), do: {:error, :invalid_family}

  defp unwrap({:ok, value}), do: value
  defp unwrap({:error, _}), do: Repo.rollback(:invalid)
end
