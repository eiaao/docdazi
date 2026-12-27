#!/bin/sh
# DocDazi's command line inside WSL: calls docdazi-cli.exe and says who is asking. What waits for
# remarks waits here and not in Windows, so that it ends with the AI it belongs to.

exe='' # `connect` fills this in; until then it is the program beside this file.

if [ -z "$exe" ]; then
  here=$(cd "$(dirname "$0")" && pwd) || exit 1
  exe=$here/docdazi-cli.exe
fi
if [ ! -f "$exe" ]; then
  echo "docdazi: 找不到 $exe。文档搭子可能换了位置，请重新接入。 / DocDazi is not where it was; connect it again." >&2
  exit 1
fi
if [ -z "$WSL_DISTRO_NAME" ]; then
  echo "docdazi: WSL_DISTRO_NAME is not set" >&2
  exit 1
fi

# The AI is the nearest program above this one that is not a shell.
ai=$PPID
while [ "$ai" -gt 1 ]; do
  name=$(cat "/proc/$ai/comm" 2>/dev/null) || break
  case $name in
    sh | bash | dash | zsh | fish | ksh) ai=$(sed 's/.*) [^ ]* \([0-9]*\) .*/\1/' "/proc/$ai/stat") ;;
    *) break ;;
  esac
done
# With the time it started: its number may be another's one day.
key=wsl-$WSL_DISTRO_NAME-$ai-$(sed 's/.*) //' "/proc/$ai/stat" | cut -d ' ' -f 20)
case ${CLAUDECODE:+claude}$name in
  *claude*) tool='Claude Code' ;;
  codex*) tool=Codex ;;
  gemini*) tool='Gemini CLI' ;;
  *) tool=AI ;;
esac

# What the AI types: the short name where that is found.
bin=$HOME/.local/bin
case :$PATH: in
  *":$bin:"*) script=docdazi ;;
  *) script=$bin/docdazi ;;
esac

call() {
  drive=$(wslpath 'C:\')
  "$exe" --wsl "$WSL_DISTRO_NAME" --mount "${drive%c/}" --cwd "$PWD" --home "$HOME" --session "$key" --tool "$tool" --script "$script" \
    --claude "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" "$@"
}

alive() {
  [ -d "/proc/$ai" ] && { read -r owner <"$dir/owner"; } 2>/dev/null && [ "$owner" = "$me" ]
}

# While the AI is at work nothing waits, but it is there: this says so until the next one waits.
if [ "$1" = busy ]; then
  dir=$2 me=$3 ai=$4
  while alive; do
    echo busy >"$dir/beat"
    sleep 5
  done
  [ -d "/proc/$ai" ] || rm -f "$dir/beat"
  exit 0
fi

# Ends with 0 when something came; it is in $text then.
await() {
  me=$$
  echo "$me" >"$dir/owner"
  trap 'alive && rm -f "$dir/beat"; exit 0' TERM HUP INT
  count=0
  while alive; do
    for batch in "$dir"/batch-*.txt; do
      taken=${batch%.txt}.taken
      if [ -f "$batch" ] && mv "$batch" "$taken" 2>/dev/null; then
        text=$(cat "$taken")
        setsid sh "$0" busy "$dir" "$me" "$ai" >/dev/null 2>&1 </dev/null &
        return 0
      fi
    done
    [ $((count % 5)) -ne 0 ] || echo waiting >"$dir/beat"
    count=$((count + 1))
    sleep 1
  done
  [ -d "/proc/$ai" ] || rm -f "$dir/beat"
  return 1
}

case $1 in
  hook)
    # `claude -p` ends by itself; nobody is to wait for it.
    case $CLAUDE_CODE_ENTRYPOINT in sdk*) exit 0 ;; esac
    dir=$(call hook) || exit 1
    [ -n "$dir" ] || exit 0
    await || exit 0
    # This is what wakes Claude Code.
    printf '%s\n' "$text" >&2
    exit 2
    ;;
  wait)
    dir=$(call wait) || exit 1
    await && printf '%s\n' "$text"
    ;;
  connect | disconnect)
    settings=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json
    mode=$(stat -c %a "$settings" 2>/dev/null)
    call "$@" || exit 1
    # Written from Windows a file has lost who may read it, and that it can be run.
    if [ -n "$mode" ] && [ "$2" = --yes ]; then
      for file in "$settings" "$settings.before-docdazi"; do
        [ ! -f "$file" ] || chmod "$mode" "$file"
      done
    fi
    [ ! -f "$bin/docdazi" ] || [ "$2" != --yes ] || chmod +x "$bin/docdazi"
    ;;
  *) call "$@" ;;
esac
