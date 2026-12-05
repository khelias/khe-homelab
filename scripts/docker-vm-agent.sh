#!/bin/bash -p
# The agent's way to docker-vm: runs one verb of scripts/agent-ops.sh as user
# agent, whose key runs nothing else. Installed as docker-vm-agent, root-owned
# on agent-vm (setup-agent-vm.sh) and on the laptop's PATH.
#
#   docker-vm-agent help
#   docker-vm-agent logs homepage since=1h
#   docker-vm-agent audio-put <sha256> < file.m4a
#
# Arguments never start with a dash, and `--` ends ssh's options, so no ssh
# option (ProxyCommand, LocalCommand, a forward) can ride along. -p skips
# BASH_ENV and the fixed PATH keeps the caller's from choosing the ssh, since
# on agent-vm this runs outside the sandbox without a tap.
set -euo pipefail
PATH=/usr/bin:/bin

if [ $# -eq 0 ]; then
  echo "usage: docker-vm-agent <verb> [key=value ...] (docker-vm-agent help lists them)" >&2
  exit 2
fi
for arg in "$@"; do
  case $arg in
    -*)
      echo "docker-vm-agent: arguments are key=value, never options: $arg" >&2
      exit 2
      ;;
  esac
done

key=$HOME/.ssh/id_ed25519_docker_vm_agent
[ -f "$key" ] || key=$HOME/.ssh/id_ed25519_docker_vm
exec ssh -F none -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new \
  -i "$key" -l agent -- docker-vm "$@"
