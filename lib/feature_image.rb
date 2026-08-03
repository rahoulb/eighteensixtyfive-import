require "zlib"

# The pool of stock feature images, and the rule for choosing one per post.
#
# There is no logo yet and no per-episode artwork, so every imported episode
# gets one of a handful of ground and matchday photographs. Baz supplied both
# the images and their descriptions; the description is used verbatim as both
# the alt text and the visible caption.
FeatureImage = Struct.new(:filename, :description) do
  def path(dir)
    File.join(dir, filename)
  end
end

module FeatureImages
  DIR = File.expand_path("../data/images", __dir__)

  CATALOGUE = [
    FeatureImage.new("europa.jpg", "The view from the Trent End"),
    FeatureImage.new("garibaldi.jpg", "The Garibaldi that we wear with pride was born in 1965"),
    FeatureImage.new("mist.jpg", "The Mist rolling in from the Trent"),
    FeatureImage.new("trent-end.jpg", "The Trent End"),
    FeatureImage.new("writeoff.jpg", "I hope anybody's not stupid enough to write us off")
  ].freeze

  # Picks by a checksum of the slug rather than round-robin over the post
  # list: round-robin repeats in date order, so an archive page shows the same
  # five photographs in the same rotation over and over. A checksum scatters
  # them.
  #
  # CRC32, not String#hash — Ruby seeds String#hash per process, so the same
  # slug would land on a different image on every run and a re-run would churn
  # every post it had already set.
  def self.for_slug(slug, catalogue: CATALOGUE)
    catalogue[Zlib.crc32(slug) % catalogue.size]
  end
end
