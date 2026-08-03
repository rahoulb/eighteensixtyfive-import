# 1865 podcast → Ghost import

One-off tool. Imports the 1865 podcast back-catalogue from the Megaphone RSS
feed into Ghost as posts, each with show notes and an embedded audio player.

Design: `~/Obsidian/Projects/1865/2026-08-03 Podcast RSS to Ghost Import - Design.md`

## Setup

    bundle install
    cp .env.example .env    # then fill in the real staff token

The staff token comes from Ghost Admin → your profile → API keys. The account
is on a pre-release plan with no custom integrations, so a staff access token
is the only route to the Admin API.

## Usage

    bin/import --dry-run            # write generated HTML to tmp/, contact Ghost for nothing
    bin/import --limit 5            # import 5 newest as drafts
    bin/import                      # import everything as drafts, resumable
    bin/import --status published   # import already-published
    bin/import --publish            # publish imported drafts with their real dates

Re-running is safe: an episode already in Ghost (matched by slug) is skipped.

## Data

`data/feed.xml` is a committed snapshot. The import always reads the snapshot,
never the network, so runs are reproducible. Refresh deliberately:

    curl -sL "https://feeds.megaphone.fm/COMG1256056289" -o data/feed.xml
