# The walk the whole-tree shell lints share. Sourced by bare-local.test.sh and
# pipe-grep-q.test.sh, so a fix to it reaches both (#780).

# shell_files dir: every shell file under dir, one path a line: *.sh, plus
# extensionless files whose first line is a bash or sh shebang. .git is skipped.
# The case reads the file's name, not its path: a dot in a folder name (a
# worktree such as p717-1210-761.1) would hide every extensionless file (#742,
# #761). The shebang is read with read and case, not piped into grep -q (#737).
shell_files() {
  local f= first=
  while IFS= read -r f; do
    case "${f##*/}" in
      *.sh) printf '%s\n' "$f" ;;
      *.*) ;;
      *) first=
         IFS= read -r first < "$f" 2>/dev/null || true
         case "$first" in '#!'*bash*|'#!'*/sh|'#!'*/sh' '*|'#!'*'env sh'*) printf '%s\n' "$f" ;; esac ;;
    esac
  done < <(find "$1" -type f ! -path '*/.git/*')
}
