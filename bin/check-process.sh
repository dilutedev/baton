# A recorded pid can be reused by an unrelated process, so being alive is not enough.
is_baton_check_process() {
  case "$(ps -ww -o command= -p "$1" 2>/dev/null)" in
  *baton-item*) return 0 ;;
  esac
  return 1
}
