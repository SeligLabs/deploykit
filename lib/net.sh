# shellcheck shell=bash
# Network hiccups: Wi-Fi dropping for a moment, a DNS lookup failing for a
# few seconds. A command that is safe to repeat is tried again when its
# output shows one (DK_NET_TRIES tries in all, a longer pause each time);
# any other failure fails at once, as before. The apply is not repeated
# blindly: stages/infra.sh plans again and continues only within the plan
# you approved.

DK_NET_TRIES=${DK_NET_TRIES:-3}
# Seconds before the second try; the third waits twice as long.
DK_NET_PAUSE=${DK_NET_PAUSE:-15}

# What a lost connection leaves in the output: Go's net package (Terraform
# and its providers), the AWS CLI, curl.
DK_NET_PATTERN='no such host|dial tcp|i/o timeout|connection reset by peer|network is unreachable|TLS handshake timeout|request send failed|Could not connect to the endpoint URL|Could not resolve host|Temporary failure in name resolution|Connection was closed before we received a valid response|EndpointConnectionError|Connect timeout on endpoint URL'

# dk_net_hiccup <log file>: the output shows a network failure.
dk_net_hiccup() { grep -qE "$DK_NET_PATTERN" "$1" 2>/dev/null; }

# dk_net_wait <try>: says why, then pauses before try <try>+1.
dk_net_wait() {
  local seconds=$(($1 * DK_NET_PAUSE))
  echo "A network error (the connection dropped, or a DNS lookup failed): trying again in ${seconds}s (try $(($1 + 1)) of $DK_NET_TRIES)." >&2
  declare -F spinner_label >/dev/null && spinner_label "network error; trying again in ${seconds}s"
  sleep "$seconds"
}

# dk_net_retry <command> [<arg> ...]: the command, again after a network
# failure. Only for commands that are safe to repeat; run in a subshell (a
# function's variables don't come back). Its stdout passes through untouched
# (a value it prints is never copied anywhere); its stderr passes through
# too and is what the network check reads. Its status is the last try's.
dk_net_retry() {
  local try=1 status log
  log="$(mktemp "${TMPDIR:-/tmp}/dk-net.XXXXXX")"
  while :; do
    # stderr through tee, stdout straight to fd 3 (this function's stdout).
    # A pipe, not 2> >(tee): bash 3.2's wait doesn't wait for a process
    # substitution, so the log could be read before tee had written it.
    # tee -i: a Ctrl-C reaches the command, not the pipe it writes into.
    { { "$@" && echo 0 >"$log.rc" || echo $? >"$log.rc"; } 2>&1 1>&3 3>&- | tee -i "$log" >&2; } 3>&1
    status="$(cat "$log.rc")"
    if ((status == 0)) || ((try >= DK_NET_TRIES)) || ! dk_net_hiccup "$log"; then
      rm -f "$log" "$log.rc"
      return "$status"
    fi
    dk_net_wait "$try"
    try=$((try + 1))
  done
}
