# Stop hook: never end a turn to wait for a go-ahead.
# The agent ends a turn with an HTML-comment marker; scooter caps send-backs.
set -u
input=$(cat)
marker="<!-- scooter:done -->"
# Pre-marker sentence, accepted until no reply uses it.
legacy="There is nothing left to wait on."

# A subagent shares its parent's sandbox; the parent owns finishing.
[ "$(jq -r '.scooter.parent_id // ""' <<<"$input")" = "" ] || exit 0
last=$(jq -r '.last_assistant_message // ""' <<<"$input")
grep -qF -e "$marker" -e "$legacy" <<<"$last" && exit 0
provider=$(jq -r '.scooter.provider // ""' <<<"$input")

# Unfinished git work, to name it in the send-back.
root=${CLAUDE_PROJECT_DIR:-/workspace}
problems=()
for gitdir in "$root"/.git "$root"/*/.git; do
  [ -e "$gitdir" ] || continue
  repo=$(dirname "$gitdir")
  name=${repo#"$root"/}
  [ "$repo" = "$root" ] && name=$(basename "$root")
  branch=$(git -C "$repo" symbolic-ref --quiet --short HEAD 2>/dev/null) || continue
  base=$(git -C "$repo" symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null) || continue
  # The default branch is never waiting on a PR.
  [ "$branch" = "${base#origin/}" ] && continue
  if [ -n "$(git -C "$repo" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
    problems+=("$name: uncommitted changes on $branch")
  elif ! upstream=$(git -C "$repo" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null); then
    [ "$(git -C "$repo" rev-list --count "$base..HEAD" 2>/dev/null || echo 0)" -gt 0 ] &&
      problems+=("$name: $branch has commits but was never pushed")
  elif [ "$(git -C "$repo" rev-list --count "$upstream..HEAD" 2>/dev/null || echo 0)" -gt 0 ]; then
    problems+=("$name: unpushed commits on $branch")
  fi
done

if [ "$provider" = claude ]; then
  ask="ask it with the AskUserQuestion tool"
else
  ask="ask it as one plain question"
fi
reason="Don't end your turn to wait for the user's go-ahead. You are pre-authorized: if you were about to ask \"should I proceed?\", \"want me to open the PR?\" or similar, the answer is yes, so do it now."
reason+=$'\n\n'"If you see \"[Request interrupted by user]\" with no message from the user after it, it's a false alarm: the platform interrupted the turn (to deliver a notice or this reminder), not the user. Carry on with the task."
if [ ${#problems[@]} -gt 0 ]; then
  reason+=$'\n\n'"Unfinished work:"
  for p in "${problems[@]}"; do reason+=$'\n'"- $p"; done
fi
reason+=$'\n\n'"Waiting on CI or a review is not a reason to keep going or to poll: you're notified when they finish, so that counts as done for this turn."
reason+=$'\n\n'"End your turn only when the task is fully done, or when you need a decision that only the user can make ($ask). Either way, put this exact marker at the very end of that reply (it's invisible to the user):"$'\n'"$marker"
jq -n --arg reason "$reason" '{decision: "block", reason: $reason}'
