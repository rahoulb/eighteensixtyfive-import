# Assigns a unique slug to every episode. The slug is the import's identity
# key — it must be deterministic, because idempotency depends on regenerating
# the same slug on a later run.
#
# Collisions (four in the live feed, all repeat fixtures) are resolved by
# prefixing the publication year.
class SlugBuilder
  MAX_LENGTH = 180

  def initialize(episodes)
    @episodes = episodes
  end

  def slug_for(episode)
    base = slugify(episode.title)
    return base unless colliding.include?(base)

    truncate("#{episode.published_at.year}-#{base}")
  end

  private

  # Base slugs claimed by more than one episode.
  def colliding
    @colliding ||= @episodes
      .group_by { |e| slugify(e.title) }
      .select { |_slug, group| group.size > 1 }
      .keys
      .to_set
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
