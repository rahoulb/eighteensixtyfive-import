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

  # Artwork Baz set by hand before the backfill ran. Those posts already have
  # an image so the backfill leaves them alone, but they went up with no alt
  # text — hence a separate pass that describes the image rather than choosing
  # one.
  HAND_PICKED = {
    "group-of-death-title" => "1865: Group of Death",
    "magic" => "We all agree, Nottingham Forest are magic"
  }.freeze

  # Filename stem -> description, for every image we have words for.
  #
  # Matched on the stem rather than the whole filename because Ghost
  # uniquifies uploads by appending a counter: "trent-end-4.jpeg" and
  # "trent-end.jpg" are the same photograph, uploaded twice.
  DESCRIPTIONS = CATALOGUE.to_h { |image| [File.basename(image.filename, ".*"), image.description] }
    .merge(HAND_PICKED)
    .freeze

  # The description for an already-uploaded image, or nil if we have none.
  # Longest stem first, so "group-of-death-title" is tried before a shorter
  # stem that happens to prefix it.
  def self.describe(url)
    name = File.basename(url.to_s)
    stem = DESCRIPTIONS.keys.sort_by { |k| -k.length }
      .find { |k| name == k || name.start_with?("#{k}.", "#{k}-") }
    DESCRIPTIONS[stem]
  end
end
