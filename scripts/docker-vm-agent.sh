#!/bin/bash -p
# The agent's way to docker-vm: runs one verb of scripts/agent-ops.sh as user
# agent, whose key runs nothing else. Installed as docker-vm-agent, root-owned
# on agent-vm (setup-agent-vm.sh) and on the laptop's PATH.
#
#   docker-vm-agent help
#   docker-vm-agent logs homepage since=1h
#   docker-vm-agent audio-put <sha256> < file.m4a
#   docker-vm-agent print-put <key> <sha256> file=<path>
#   docker-vm-agent print-get <key> <sha256> file=<path>
#
# Arguments never start with a dash, and `--` ends ssh's options, so no ssh
# option (ProxyCommand, LocalCommand, a forward) can ride along. -p skips
# BASH_ENV and the fixed PATH keeps the caller's from choosing the ssh, since
# on agent-vm this runs outside the sandbox without a tap.
#
# file= stands in for a redirect, which on agent-vm would keep the call in
# the sandbox. The script then reads or writes a file outside the sandbox, so
# only under khe-workshop-data's projects/, by the real path. A put sends a
# file's bytes unread: the dispatcher keeps them only if the caller already
# knew their hash, so the store never hands a caller a file it could not
# read. A get never replaces a file.
set -euo pipefail
PATH=/usr/bin:/bin

die() {
  echo "docker-vm-agent: $*" >&2
  exit 2
}

if [ $# -eq 0 ]; then
  echo "usage: docker-vm-agent <verb> [key=value ...] (docker-vm-agent help lists them)" >&2
  exit 2
fi
for arg in "$@"; do
  case $arg in
    -*) die "arguments are key=value, never options: $arg" ;;
  esac
done

file=
case $1 in
  print-put | print-get)
    case " $*" in
      *" file="*)
        [ $# -eq 4 ] && [[ $3 =~ ^[0-9a-f]{64}$ && $4 == file=?* ]] ||
          die "$1 takes <key> <sha256> file=<path>"
        file=${4#file=}
        set -- "$1" "$2" "$3"
        ;;
    esac
    ;;
esac

key=$HOME/.ssh/id_ed25519_docker_vm_agent
[ -f "$key" ] || key=$HOME/.ssh/id_ed25519_docker_vm
remote=(ssh -F none -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new
  -i "$key" -l agent -- docker-vm)
[ -n "$file" ] || exec "${remote[@]}" "$@"

# The home of the passwd entry, since the caller chooses HOME.
home=$(eval "echo ~$(id -un)")
home=$(cd -P -- "$home" && pwd -P)
name=${file##*/}
case $name in '' | .*) die "not a file name: $file" ;; esac
dir=.
case $file in */*) dir=${file%/*} ;; esac
cd -P -- "${dir:-/}" 2> /dev/null || die "no such folder: $dir"
real=$(pwd -P)
allowed=
# The workspace's place on agent-vm and on the laptop. Symlinks are resolved
# in $real and not here, so a linked projects/ is in neither.
for root in "$home/khe" "$home/Projects/khe"; do
  case $real/ in "$root/repos/khe-workshop-data/projects/"*) allowed=1 ;; esac
done
[ -n "$allowed" ] || die "file= is only under khe-workshop-data projects/: $file"

hash_of() {
  if command -v sha256sum > /dev/null; then sha256sum; else shasum -a 256; fi < "$1" | awk '{print $1}'
}

if [ "$1" = print-put ]; then
  [ -f "./$name" ] && [ ! -L "./$name" ] || die "not a plain file: $file"
  exec "${remote[@]}" "$@" < "./$name"
fi

if [ -e "./$name" ] || [ -L "./$name" ]; then
  [ -f "./$name" ] && [ ! -L "./$name" ] && [ "$(hash_of "./$name")" = "$3" ] ||
    die "something else is there, and a get never replaces it: $file"
  echo "already there: $file"
  exit 0
fi
tmp=.get.$$.$RANDOM$RANDOM
# noclobber: a new file, never one written through a link put in its place.
set -C
exec 3> "./$tmp" || die "cannot write in $dir"
set +C
trap 'rm -f "./${tmp:?}"' EXIT
rc=0
"${remote[@]}" "$@" >&3 || rc=$?
exec 3>&-
[ "$rc" -eq 0 ] || exit "$rc"
[ "$(hash_of "./$tmp")" = "$3" ] || die "the bytes do not hash to $3"
# A hard link fails on a file that appeared meanwhile. -n does not follow a
# link to a folder, -P not one put in the temp file's place.
ln -P -n -- "./$tmp" "./$name" || die "could not put it at $file"
echo "got $file"
