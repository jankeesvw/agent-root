#!/usr/bin/env bash
# Runs agent-root against stand-ins for pkexec and omarchy-shell that write
# down how they were called, so no dialog appears.
set -uo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
script="$root/agent-root"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

stubs="$work/stubs"
log="$work/log"
mkdir -p "$stubs"

# Each stand-in writes one line per argument, so quoting is visible.
# PKEXEC_SLEEP makes pkexec wait like a dialog nobody answers.
cat >"$stubs/pkexec" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$LOG/pkexec"
[ -n "${PKEXEC_SLEEP:-}" ] && exec sleep "$PKEXEC_SLEEP"
exit "${PKEXEC_EXIT:-0}"
EOF
# Without OMARCHY it answers like omarchy-shell on a desktop where the
# Omarchy shell isn't running. OMARCHY=ok is a shell that takes the label,
# OMARCHY=old one from before the polkit dialog could carry one.
cat >"$stubs/omarchy-shell" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$LOG/omarchy-shell"
case "${OMARCHY:-}" in
  ok) echo ok ;;
  old) echo "Function not found." >&2 && exit 1 ;;
  *) echo "omarchy-shell is not running" >&2 && exit 1 ;;
esac
EOF
chmod +x "$stubs"/*

# A PATH with the basics but no pkexec or omarchy-shell, to add stubs to.
bare="$work/bare"
mkdir -p "$bare"
for tool in bash env sed realpath dirname ls sleep cat; do
  ln -s "$(type -P "$tool")" "$bare/$tool"
done

# A program you can change yourself, which agent-root should refuse.
mkdir -p "$work/mine"
printf '#!/bin/sh\nexit 0\n' >"$work/mine/tool"
chmod +x "$work/mine/tool"

ls_path="$(type -P ls)"
touch_path="$(type -P touch)"
sed_path="$(type -P sed)"

failures=0
passed=0

# Runs agent-root with stdin from /dev/null, the way an agent runs it.
run() {
  rm -rf "$log"
  mkdir -p "$log"
  output=$(LOG="$log" PATH="${TEST_PATH:-$stubs:$PATH}" "$script" "$@" 2>&1 </dev/null)
  status=$?
}

check() {
  local name="$1"
  shift
  if "$@"; then
    passed=$((passed + 1))
  else
    failures=$((failures + 1))
    echo "FAIL: $name"
    echo "  status: $status"
    echo "  output: $output"
  fi
}

called_with() {
  [ "$(cat "$log/$1" 2>/dev/null)" = "$2" ]
}

mentions() {
  grep -qF -- "$2" "$log/$1" 2>/dev/null
}

no_process() {
  ! pgrep -f "$1" >/dev/null
}

unset AGENT_ROOT_REASON AGENT_ROOT_HINT AGENT_ROOT_ALLOW_USER_PATHS
unset PKEXEC_EXIT PKEXEC_SLEEP TEST_PATH OMARCHY

# Usage

run
check "no arguments is a usage error" [ "$status" -eq 64 ]
check "no arguments prints the usage" grep -q "usage: agent-root" <<<"$output"

run "List /root"
check "a reason without a command is a usage error" [ "$status" -eq 64 ]
check "nothing runs without a command" [ ! -e "$log/pkexec" ]

run "List /root" ""
check "an empty command is a usage error" [ "$status" -eq 64 ]
check "nothing runs for an empty command" [ ! -e "$log/pkexec" ]

run "Run as alice" --user alice ls
check "a command starting with a dash is refused" [ "$status" -eq 64 ]
check "it does not reach pkexec as an option" [ ! -e "$log/pkexec" ]

run --help
check "--help exits cleanly" [ "$status" -eq 0 ]
check "--help prints the usage" grep -q "usage: agent-root" <<<"$output"

# Running a command

run "List /root" ls -la /root
check "the command runs through pkexec by its full path" called_with pkexec "--disable-internal-agent"$'\n'"$ls_path"$'\n-la\n/root'
check "it exits like pkexec" [ "$status" -eq 0 ]

run "Make a file" touch "" "/tmp/a file with spaces"
check "arguments keep their spaces and empty ones" called_with pkexec "--disable-internal-agent"$'\n'"$touch_path"$'\n\n/tmp/a file with spaces'

run "Edit a file" sed -i 's/<b>x/&y/' /etc/hosts
check "the command reaches pkexec unchanged" called_with pkexec "--disable-internal-agent"$'\n'"$sed_path"$'\n-i\ns/<b>x/&y/\n/etc/hosts'

# Which program runs

run "Run something" no-such-command-here
check "an unknown command exits 127" [ "$status" -eq 127 ]
check "and never reaches pkexec" [ ! -e "$log/pkexec" ]

run "Run my tool" "$work/mine/tool"
check "a program you can change yourself is refused" [ "$status" -eq 64 ]
check "it says why" grep -q "you can change it yourself" <<<"$output"
check "and never reaches pkexec" [ ! -e "$log/pkexec" ]

TEST_PATH="$work/mine:$stubs:$PATH" run "Run the tool" tool
check "so is one found first in your PATH" [ "$status" -eq 64 ]

AGENT_ROOT_ALLOW_USER_PATHS=1 run "Run my tool" "$work/mine/tool"
check "AGENT_ROOT_ALLOW_USER_PATHS lets it run" called_with pkexec "--disable-internal-agent"$'\n'"$work/mine/tool"

# The reason from the environment, for yay and paru

AGENT_ROOT_REASON="List /root" run ls /root
check "the reason can come from the environment" mentions omarchy-shell "List /root"
check "then every argument is the command" called_with pkexec "--disable-internal-agent"$'\n'"$ls_path"$'\n/root'

AGENT_ROOT_REASON="An old reason" run "List /root" ls /root
check "a leftover AGENT_ROOT_REASON next to a reason is refused" [ "$status" -eq 64 ]
check "it says why" grep -q "AGENT_ROOT_REASON is set" <<<"$output"
check "and nothing runs" [ ! -e "$log/pkexec" ]

# Outcomes

PKEXEC_EXIT=126 run "List /root" ls /root
check "a dismissed dialog exits 126" [ "$status" -eq 126 ]

PKEXEC_EXIT=1 run "List /root" ls /root
check "a failing command exits like it" [ "$status" -eq 1 ]

rm -rf "$log"
mkdir -p "$log"
LOG="$log" PKEXEC_SLEEP=37.5 PATH="$stubs:$PATH" "$script" "List /root" ls /root </dev/null >/dev/null 2>&1 &
pid=$!
for _ in $(seq 50); do [ -e "$log/pkexec" ] && break; sleep 0.1; done
sleep 0.2
kill -TERM "$pid"
wait "$pid"
status=$?
output=""
check "an interrupted run exits 143" [ "$status" -eq 143 ]
sleep 0.2
check "and takes pkexec and its dialog down with it" no_process "sleep 37.5"

# Without pkexec

TEST_PATH="$bare" run "List /root" ls /root
check "without pkexec it exits 127" [ "$status" -eq 127 ]
check "and says what is missing" grep -q "pkexec not found" <<<"$output"

# The reason in Omarchy's dialog

OMARCHY=ok run "List /root" ls /root
check "it gives Omarchy the reason for this command line" called_with omarchy-shell $'omarchy.polkit\nexpect\n'"$ls_path"$' /root\nList /root'
check "and runs the command through pkexec" called_with pkexec "--disable-internal-agent"$'\n'"$ls_path"$'\n/root'
check "and exits like it" [ "$status" -eq 0 ]

OMARCHY=ok PKEXEC_EXIT=126 run "List /root" ls /root
check "a dismissed Omarchy dialog still exits 126" [ "$status" -eq 126 ]

run "List /root" ls /root
check "without Omarchy's shell the command still runs" called_with pkexec "--disable-internal-agent"$'\n'"$ls_path"$'\n/root'
check "and nothing is printed about it" [ -z "$output" ]

OMARCHY=old run "List /root" ls /root
check "nor with an Omarchy from before the label" [ "$status" -eq 0 ]

OMARCHY=ok AGENT_ROOT_HINT="Touch your security key" run "List /root" ls /root
check "the hint goes in the dialog after the reason" mentions omarchy-shell "List /root · Touch your security key"

OMARCHY=ok run $'List\n/root' ls /root
check "the label stays on one line" mentions omarchy-shell "List /root"

long="$(printf 'x%.0s' {1..80})"
OMARCHY=ok run "List /root" ls "/root/$long"
line="$ls_path /root/$long"
short="$(head -c 38 <<<"$line") ... $(printf '%s' "$line" | tail -c 37)"
check "a long command line is labeled as the dialog cuts it" mentions omarchy-shell "$short"
check "and still runs" called_with pkexec "--disable-internal-agent"$'\n'"$ls_path"$'\n'"/root/$long"

wide="$(printf 'é%.0s' {1..40})"
OMARCHY=ok run "List /root" ls "/root/$wide"
line="$ls_path /root/$wide"
short="$(head -c 38 <<<"$line") ... $(printf '%s' "$line" | tail -c 37)"
check "it is cut by bytes, like pkexec does" mentions omarchy-shell "$short"

OMARCHY=ok run "List a file" ls "/root/it's"
check "a command line with a quote gets the label too" mentions omarchy-shell "$ls_path /root/it's"

mkdir -p "$work/only-pkexec"
ln -s "$stubs/pkexec" "$work/only-pkexec/pkexec"
TEST_PATH="$work/only-pkexec:$bare" run "List /root" "$ls_path" /root
check "without omarchy-shell installed the command still runs" [ "$status" -eq 0 ]
check "and nothing is printed about it" [ -z "$output" ]

echo "$passed passed, $failures failed"
[ "$failures" -eq 0 ]
