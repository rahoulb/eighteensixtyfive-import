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

### Feature images

    bin/backfill-images --dry-run   # print the image each post would get; write nothing
    bin/backfill-images --limit 2   # update 2 posts
    bin/backfill-images             # update every post that has no image

Re-running is safe here too: a post that already has a feature image is left
alone, so hand-picked artwork is never overwritten.

Pacing applies to both commands. `--delay 1.0` is the setting that completed
the original import with zero failures; the 0.4s default is untested at scale.
See `GhostClient::RATE_LIMIT_STATUSES` for why this matters — Ghost Pro's
Fastly edge answers a fast bulk run with an undocumented, bodyless 459.

## Data

`data/feed.xml` is a committed snapshot. The import always reads the snapshot,
never the network, so runs are reproducible. Refresh deliberately:

    curl -sL "https://feeds.megaphone.fm/COMG1256056289" -o data/feed.xml

`data/images/` holds the feature-image pool: Baz's photographs, downscaled to
2000px and stripped of metadata. Strip metadata on anything added here — the
originals were iPhone photos carrying GPS coordinates, which must not be
published. Descriptions live in `lib/feature_image.rb` and are used verbatim
as both alt text and visible caption.

    magick original.jpeg -auto-orient -strip -resize '2000x2000>' -quality 82 data/images/name.jpg
