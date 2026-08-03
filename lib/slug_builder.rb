require "digest"

# Assigns a unique slug to every episode. The slug is the import's identity
# key — it must be deterministic, because idempotency depends on regenerating
# the same slug on a later run.
#
# Collisions (four in the live feed, all repeat fixtures) are resolved by
# prefixing the publication year. If two colliding episodes also share a
# year, the full publication date (YYYY-MM-DD) is tried next — a date is
# meaningful to a reader in a way an ordinal suffix is not. If they also
# share the exact same date, they are disambiguated with a stable ordinal,
# ranked by guid — sorting by guid (rather than feed/array order) keeps the
# tiebreak deterministic across separate runs, and guarantees uniqueness can
# never fail. Titles that slugify to nothing (all non-ASCII, or all
# punctuation) fall back to a guid-based slug so a post never gets an empty
# or malformed identity key.
class SlugBuilder
  MAX_LENGTH = 180

  def initialize(episodes)
    @episodes = episodes
  end

  def slug_for(episode)
    base = base_slug(episode)
    group = colliding[base]
    return base unless group

    year_prefixed = truncate("#{episode.published_at.year}-#{base}")

    same_year = group.select { |e| e.published_at.year == episode.published_at.year }
    return year_prefixed if same_year.size <= 1

    date_prefixed = truncate("#{date_key(episode)}-#{base}")

    same_date = same_year.select { |e| date_key(e) == date_key(episode) }
    return date_prefixed if same_date.size <= 1

    ordinal = same_date
      .sort_by { |e| e.guid.to_s }
      .find_index { |e| e.guid == episode.guid } + 1
    truncate("#{date_prefixed}-#{ordinal}")
  end

  private

  def date_key(episode)
    episode.published_at.strftime("%Y-%m-%d")
  end

  # Base slugs (post fallback) claimed by more than one episode, mapped to
  # their full episode group.
  def colliding
    @colliding ||= @episodes
      .group_by { |e| base_slug(e) }
      .select { |_slug, group| group.size > 1 }
  end

  # The slugified title, or — if the title has no sluggable characters — a
  # deterministic guid-based fallback so no episode ever gets an empty slug.
  def base_slug(episode)
    slug = slugify(episode.title)
    slug.empty? ? fallback_slug(episode) : slug
  end

  def fallback_slug(episode)
    guid_slug = slugify(episode.guid.to_s)
    return truncate("episode-#{guid_slug}") unless guid_slug.empty?

    truncate("episode-#{Digest::MD5.hexdigest(episode.guid.to_s)}")
  end

  def slugify(title)
    ascii = title.unicode_normalize(:nfkd).encode("ASCII", invalid: :replace, undef: :replace, replace: "")
    truncate(ascii.gsub(/['`’]/, "").downcase.gsub(/[^a-z0-9]+/, "-").gsub(/\A-|-\z/, ""))
  end

  # Cuts at a hyphen boundary so a truncated slug never ends mid-word.
  def truncate(slug)
    return slug if slug.length <= MAX_LENGTH

    slug[0, MAX_LENGTH].sub(/-[^-]*\z/, "").sub(/-\z/, "")
  end
end
