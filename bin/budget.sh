# Time budgets, shared by baton (the board and the watcher) and baton-item
# (the pause). A stage is on the clock from the moment baton's own files say
# it began; no agent reports the time.

# budget_limit <marker_dir> <proposal|item|final-review|on-overrun> -> the
# value the session started with, or the built-in default.
budget_limit() {
  local value
  value="$(sed -n "s/^$2=//p" "$1/budget/limits" 2>/dev/null | tail -n 1)"
  if [ "$2" = on-overrun ]; then
    [ "$value" = pause ] && echo pause || echo notify
    return 0
  fi
  case "$value" in
  "" | *[!0-9]*)
    case "$2" in
    proposal) echo 30 ;;
    item) echo 60 ;;
    final-review) echo 90 ;;
    esac
    ;;
  *) echo "$value" ;;
  esac
}

budget_file_seconds() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null
}

# budget_stage <marker_dir> -> "<key> <start, epoch seconds> <budget, minutes>
# <label>" for the stage on the clock. Nothing when no stage is running (no
# goal yet, between items, waiting for the owner's ok, finished), when its
# budget is 0, or when it began before baton recorded start times.
budget_stage() {
  local marker_dir="$1" key="" started="" label="" budget dir item
  [ -f "$marker_dir/slug" ] || return 0
  if [ -f "$marker_dir/proposal" ]; then
    key=proposal
    label="proposal phase"
    started="$(budget_file_seconds "$marker_dir/proposal")"
    budget="$(budget_limit "$marker_dir" proposal)"
  elif [ -f "$marker_dir/final/phase" ]; then
    [ "$(cat "$marker_dir/final/phase")" = review ] && [ "$(cat "$marker_dir/final/verdict" 2>/dev/null)" != PASS ] &&
      [ ! -s "$marker_dir/final/approved_commit" ] || return 0
    key=final-review
    label="final review"
    started="$(cat "$marker_dir/final/started" 2>/dev/null)"
    budget="$(budget_limit "$marker_dir" final-review)"
  else
    for dir in "$marker_dir"/items/*/; do
      [ -f "$dir/started" ] || continue
      [ "$(cat "$dir/verdict" 2>/dev/null)" != PASS ] || continue
      item="$(basename "$dir")"
      key="item-$item"
      label="item $item"
      started="$(cat "$dir/started")"
    done
    budget="$(budget_limit "$marker_dir" item)"
  fi
  case "$started" in "" | *[!0-9]*) return 0 ;; esac
  [ -n "$key" ] && [ "$budget" -gt 0 ] || return 0
  echo "$key $started $budget $label"
}

# budget_elapsed <start, epoch seconds> -> whole minutes since then.
budget_elapsed() {
  echo $((($(date +%s) - $1) / 60))
}

# budget_allowed <marker_dir> <key> <budget> -> the budget plus whatever the
# owner added with 'baton extend', in minutes.
budget_allowed() {
  local extra
  extra="$(cat "$1/budget/$2.extra" 2>/dev/null || true)"
  case "$extra" in "" | *[!0-9]*) extra=0 ;; esac
  echo $(($3 + extra))
}
