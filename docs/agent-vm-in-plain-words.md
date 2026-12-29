# The agent on agent-vm, in plain words

agent-vm runs a Claude Code agent that the operator starts and steers from
the phone. This page says what it can and cannot do, and why. The detail is
in [agent-vm.md](../infrastructure/agent-vm.md) and
[SECURITY.md](../SECURITY.md#the-workspace-agent-agent-vm).

## What it can do

- **Change code.** It edits the estate's repos, commits through the
  workspace's commit gate, pushes, opens pull requests and turns on
  auto-merge. Why: that is the work it is there for, and the gate, CI and
  GitHub's branch rules check every push.
- **Read the homelab.** It reads logs, metrics and alerts through Grafana,
  and runs `docker-vm-agent <verb>` on docker-vm, which only does what
  `docker-vm-agent help` lists: reading containers, logs, the host, the
  journal and the firewall, restarting one container, and adding a bedtime
  story's audio file. Why: diagnosis needs to see the host, and a fixed
  list on docker-vm decides what that command can do, so it needs no tap.
- **Control the house, after a tap.** Each Home Assistant call waits for
  the operator's yes on the phone. Why: it moves real things in the house.
- **Use the 3D printer.** It reads the printer, slices and uploads a file,
  and starts a print only after the operator's yes. Why: a print runs for
  hours on a machine nobody may be watching.

## What it cannot do

- **Be root on docker-vm.** Its user there has no sudo and no docker
  group, and its key runs nothing but that list. Root work goes through git
  and a deploy, or the operator runs it. Why: docker-vm holds every service
  and the family's data.
- **Read its keys.** The ssh keys, the Home Assistant and Grafana tokens and
  Claude's own credentials are out of its reach; only the GitHub token
  stays readable, because git needs it. Why: a session that read something
  hostile should have as little as possible to send.
- **Reach hosts off its list.** Its commands reach only GitHub, npm, PyPI,
  Anthropic, Debian, Playwright's browser downloads and Hinnavaatlus, which
  khe-deals reads, besides
  `docker-vm-agent` and what the operator taps through. Why: what it cannot
  reach it cannot send data to.
- **See the photos.** Immich, worked through: agent-vm holds no Immich key,
  and `photos.khe.ee` is not on the host list, so neither a command nor a
  stray token gets there. Why: the photo library is the family's most
  private data and no agent task needs it.
- **Do as it likes at night.** One job runs alone here: the factory, which
  finishes one marked work card a night. It has less than the sessions the
  operator starts: a user of its own that cannot see theirs, no house, no
  printer, no docker-vm, no home network and no way to change its own rules. What changes a look or words waits for the
  operator. Why: a job nobody watches is where a hostile text would do harm.
