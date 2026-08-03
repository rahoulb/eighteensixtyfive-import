require "fileutils"

# Orchestrates the import. Every operation is idempotent: the slug is the
# identity, so a re-run after a crash resumes rather than duplicating.
class Importer
  Result = Struct.new(:succeeded, :skipped, :failed) do
    def summary
      lines = ["succeeded: #{succeeded}", "skipped: #{skipped}", "failed: #{failed.size}"]
      failed.each { |slug, message| lines << "  FAILED #{slug}: #{message}" }
      lines.join("\n")
    end
  end

  INTERNAL_TAG_SLUG = "hash-podcast"

  def initialize(client:, episodes:, transformer:)
    @client = client
    @episodes = episodes
    @transformer = transformer
  end

  def import(limit:, status:)
    succeeded = 0
    skipped = 0
    failed = []

    selected(limit).each do |post|
      if @client.post_exists?(post.slug)
        skipped += 1
        log "skip   #{post.slug}"
        next
      end

      created = @client.create_post(post, status: status)
      created_slug = created && created["slug"]

      # Ghost uniquifies slugs across posts *and* pages. post_exists? only
      # checks posts, so a collision with a page slug 404s the existence
      # check, Ghost silently stores this under e.g. "-2", and a re-run
      # would keep creating duplicates while every run reports success.
      # Catch that here rather than trusting a 200 response blindly. Guard
      # against create_post returning nil too — undocumented, but a raise
      # here would abort the whole run instead of failing one episode.
      if created_slug != post.slug
        failed << [post.slug, "Ghost stored this under slug #{created_slug.inspect} instead of #{post.slug.inspect} — probable collision with an existing post or page slug"]
        log "FAIL   #{post.slug}: created as #{created_slug.inspect}"
        next
      end

      succeeded += 1
      log "create #{post.slug}"
    rescue GhostClient::Error => e
      failed << [post.slug, e.message]
      log "FAIL   #{post.slug}: #{e.message}"
    end

    Result.new(succeeded: succeeded, skipped: skipped, failed: failed)
  end

  # Publishes imported drafts with their real dates. Ghost nulls published_at
  # on drafts, so bulk-publishing in Ghost Admin would stamp every episode
  # with today — this replays each episode's actual publication date instead.
  def publish_all(limit: nil)
    by_slug = selected(limit).to_h { |post| [post.slug, post] }
    succeeded = 0
    skipped = 0
    failed = []

    @client.find_by_tag(INTERNAL_TAG_SLUG).each do |remote|
      post = by_slug[remote["slug"]]

      if post.nil? || remote["status"] == "published"
        skipped += 1
        next
      end

      @client.publish(id: remote["id"], updated_at: remote["updated_at"], published_at: post.published_at)
      succeeded += 1
      log "publish #{remote["slug"]}"
    rescue GhostClient::Error => e
      failed << [remote["slug"], e.message]
      log "FAIL    #{remote["slug"]}: #{e.message}"
    end

    Result.new(succeeded: succeeded, skipped: skipped, failed: failed)
  end

  def dry_run(limit:, dir: "tmp/dry-run")
    FileUtils.mkdir_p(dir)

    written = selected(limit).each do |post|
      File.write(File.join(dir, "#{post.slug}.html"), <<~HTML)
        <!-- title:      #{post.title} -->
        <!-- slug:       #{post.slug} -->
        <!-- published:  #{post.published_at.iso8601} -->
        <!-- tags:       #{post.tag_names.join(", ")} -->
        <!-- excerpt:    #{post.custom_excerpt} -->
        #{post.html}
      HTML
    end

    Result.new(succeeded: written.size, skipped: 0, failed: [])
  end

  private

  def posts
    @posts ||= @episodes.map { |episode| @transformer.call(episode) }
  end

  def selected(limit)
    limit ? posts.first(limit) : posts
  end

  def log(message)
    puts message
  end
end
