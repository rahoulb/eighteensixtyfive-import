require "json"
require "fileutils"

# Gives every imported episode a feature image.
#
# The import created posts without one — there was no artwork at the time.
# This walks the #podcast-tagged posts and fills the gap from a small pool of
# stock photographs (see FeatureImages).
#
# Idempotent by the same principle as the import: a post that already has a
# feature_image is left alone, so a re-run after a failure resumes rather than
# overwriting. That also means hand-picked artwork is never clobbered.
class FeatureImageBackfill
  INTERNAL_TAG_SLUG = "hash-podcast"

  # cache_path, when given, remembers the URL Ghost assigned each uploaded
  # image. Without it a `--limit 2` smoke test followed by a full run would
  # leave two copies of every photograph in the media library, and a resumed
  # run after a failure would add another set each time.
  def initialize(client:, catalogue: FeatureImages::CATALOGUE, dir: FeatureImages::DIR, cache_path: nil)
    @client = client
    @catalogue = catalogue
    @dir = dir
    @cache_path = cache_path
  end

  def run(limit: nil)
    succeeded = 0
    skipped = 0
    failed = []

    posts = @client.find_by_tag(INTERNAL_TAG_SLUG)
    needing = posts.reject { |post| post["feature_image"] }
    skipped += posts.size - needing.size
    needing = needing.first(limit) if limit

    return Importer::Result.new(succeeded: 0, skipped: skipped, failed: []) if needing.empty?

    assignments = needing.to_h { |post| [post, FeatureImages.for_slug(post["slug"], catalogue: @catalogue)] }

    # Uploaded once, up front, and reused across every post — uploading per
    # post would put 500 copies of five photographs in the media library.
    urls = upload(assignments.values.uniq)

    assignments.each do |post, image|
      @client.update_post(id: post["id"], updated_at: post["updated_at"], fields: {
        feature_image: urls.fetch(image.filename),
        feature_image_alt: image.description,
        feature_image_caption: image.description
      })
      succeeded += 1
      log "image  #{post["slug"]} -> #{image.filename}"
    rescue GhostClient::Error => e
      failed << [post["slug"], e.message]
      log "FAIL   #{post["slug"]}: #{e.message}"
    end

    Importer::Result.new(succeeded: succeeded, skipped: skipped, failed: failed)
  end

  # Fills in alt text on posts that have an image but no description of it —
  # the artwork Baz picked by hand, which #run deliberately skips. Sets alt
  # text only: these posts were curated, and a visible caption is a change to
  # how they look, not an accessibility fix.
  #
  # An image we have no words for is reported, never guessed at.
  def backfill_alt_text(limit: nil)
    succeeded = 0
    skipped = 0
    failed = []

    posts = @client.find_by_tag(INTERNAL_TAG_SLUG)
    needing = posts.select { |post| post["feature_image"] && post["feature_image_alt"].to_s.strip.empty? }
    skipped += posts.size - needing.size
    needing = needing.first(limit) if limit

    needing.each do |post|
      description = FeatureImages.describe(post["feature_image"])

      if description.nil?
        skipped += 1
        log "SKIP   #{post["slug"]}: no description for #{File.basename(post["feature_image"])}"
        next
      end

      @client.update_post(id: post["id"], updated_at: post["updated_at"],
        fields: {feature_image_alt: description})
      succeeded += 1
      log "alt    #{post["slug"]} -> #{description.inspect}"
    rescue GhostClient::Error => e
      failed << [post["slug"], e.message]
      log "FAIL   #{post["slug"]}: #{e.message}"
    end

    Importer::Result.new(succeeded: succeeded, skipped: skipped, failed: failed)
  end

  # Reports what #run would set, as [slug, filename] pairs. Reads from Ghost —
  # the assignment depends on which posts already have an image — but uploads
  # nothing and writes nothing.
  def plan(limit: nil)
    needing = @client.find_by_tag(INTERNAL_TAG_SLUG).reject { |post| post["feature_image"] }
    needing = needing.first(limit) if limit
    needing.map { |post| [post["slug"], FeatureImages.for_slug(post["slug"], catalogue: @catalogue).filename] }
  end

  private

  def upload(images)
    cached = read_cache

    urls = images.to_h do |image|
      url = cached[image.filename]
      if url
        log "cached #{image.filename} -> #{url}"
      else
        url = @client.upload_image(image.path(@dir))
        log "upload #{image.filename} -> #{url}"
      end
      [image.filename, url]
    end

    write_cache(cached.merge(urls))
    urls
  end

  def read_cache
    return {} unless @cache_path && File.exist?(@cache_path)

    JSON.parse(File.read(@cache_path))
  rescue JSON::ParserError
    {}
  end

  def write_cache(urls)
    return unless @cache_path

    FileUtils.mkdir_p(File.dirname(@cache_path))
    File.write(@cache_path, JSON.pretty_generate(urls))
  end

  def log(message)
    puts message
  end
end
