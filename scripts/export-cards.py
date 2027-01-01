#!/usr/bin/env python3
"""Writes every work card, open and closed, to one JSON file.

Cards are GitHub issues of the private khe-meta repo (estate ADR-057), and a clone holds
no issues, so this is their only copy outside GitHub. backup.sh runs it each night:

  export-cards.py <token file> <out.json> <marker file>

The token may only read that repo's issues (docs/operational-notes.md "Work cards"). The file is
written only when every card came with all of its comments. The marker is left by the first
export: without it a missing token is one that has not been made yet, with it one that is
lost, which fails. Prints no card's text.
"""

import json
import os
import pathlib
import sys
import time
import urllib.error
import urllib.request

API = os.environ.get("KHE_GITHUB_GRAPHQL", "https://api.github.com/graphql")
# Seconds before each new try when GitHub is busy or out of reach.
PAUSES = [float(s) for s in os.environ.get("KHE_GITHUB_PAUSES", "5 30 120").split()]
QUERY = """
query($after: String) {
  repository(owner: "khelias", name: "khe-meta") {
    issues(first: 50, after: $after, orderBy: {field: CREATED_AT, direction: ASC}) {
      totalCount
      pageInfo { hasNextPage endCursor }
      nodes {
        number title body state stateReason createdAt updatedAt closedAt
        status { name }
        parent { number }
        labels(first: 50) { nodes { name } }
        assignees(first: 10) { nodes { login } }
        blockedBy(first: 50) { nodes { number } }
        comments(first: 100) { totalCount nodes { createdAt author { login } body } }
      }
    }
  }
}
"""


class Refused(Exception):
    """GitHub's answer is not a whole list of cards."""


class Busy(Refused):
    """An answer that may be another one in a moment."""


def page(token: str, after: str | None) -> dict:
    for pause in PAUSES:
        try:
            return ask(token, after)
        except Busy:
            time.sleep(pause)
    return ask(token, after)


def ask(token: str, after: str | None) -> dict:
    request = urllib.request.Request(
        API,
        data=json.dumps({"query": QUERY, "variables": {"after": after}}).encode(),
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            answer = json.load(response)
    except urllib.error.HTTPError as error:
        kind = Busy if error.code == 429 or error.code >= 500 else Refused
        raise kind(f"GitHub answered {error.code}") from None
    except (OSError, ValueError) as error:
        raise Busy(f"GitHub was not reached ({type(error).__name__})") from None
    repository = (answer.get("data") or {}).get("repository")
    if answer.get("errors") or not repository:
        raise Refused("GitHub answered with an error; does the token still read khe-meta's issues?")
    return repository["issues"]


def cards(token: str) -> list:
    found, after = [], None
    while True:
        issues = page(token, after)
        found += issues["nodes"]
        if not issues["pageInfo"]["hasNextPage"]:
            break
        after = issues["pageInfo"]["endCursor"]
    # Fewer than counted is a list cut short. A card made meanwhile may make it more.
    if not found or len(found) < issues["totalCount"]:
        raise Refused("GitHub gave fewer cards than it counts")
    if any(len(card["comments"]["nodes"]) < card["comments"]["totalCount"] for card in found):
        raise Refused("a card has more than 100 comments; read them in pages")
    return found


def main(token_file: str, out: str, marker: str) -> None:
    if not pathlib.Path(token_file).exists() and not pathlib.Path(marker).exists():
        print(f"no token in {token_file} yet, cards not exported")
        return
    token = pathlib.Path(token_file).read_text(encoding="utf-8").strip()
    found = cards(token)
    partial = pathlib.Path(out + ".part")
    partial.write_text(json.dumps(found, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    partial.replace(out)
    pathlib.Path(marker).touch()
    print(f"{len(found)} cards")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit("usage: export-cards.py <token file> <out.json> <marker file>")
    try:
        main(*sys.argv[1:])
    except (OSError, Refused) as error:
        sys.exit(f"cards not exported: {error}")
