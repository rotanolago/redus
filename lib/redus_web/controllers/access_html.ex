defmodule RedusWeb.AccessHTML do
  use RedusWeb, :html

  embed_templates "access_html/*"

  defp title(:member), do: "Member sign in"
  defp title(:admin), do: "Family admin sign in"
  defp title(:join), do: "Request family access"
  defp title(:reset), do: "Choose a new password"

  defp action(:member, slug), do: ~p"/f/#{slug}/login"
  defp action(:admin, slug), do: ~p"/f/#{slug}/admin/login"
  defp action(:join, slug), do: ~p"/f/#{slug}/join"
  defp action(:reset, slug), do: ~p"/f/#{slug}/reset"

  defp member_actions("pending"),
    do: [{"approved", "Approve"}, {"rejected", "Reject"}, {"reset", "Reset password"}]

  defp member_actions("approved"), do: [{"suspended", "Suspend"}, {"reset", "Reset password"}]

  defp member_actions("suspended"),
    do: [{"approved", "Restore access"}, {"reset", "Reset password"}]

  defp member_actions(_), do: []
end
