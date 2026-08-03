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

      @client.create_post(post, status: status)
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
  def publish_all
    by_slug = posts.to_h { |post| [post.slug, post] }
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
