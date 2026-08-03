require "spec_helper"

RSpec.describe Importer do
  let(:episodes) { FeedParser.new("spec/fixtures/feed_sample.xml").episodes }
  let(:transformer) { EpisodeTransformer.new(SlugBuilder.new(episodes)) }
  let(:client) { instance_double(GhostClient) }
  subject(:importer) { described_class.new(client: client, episodes: episodes, transformer: transformer) }

  it "creates every episode that is not already in Ghost" do
    allow(client).to receive(:post_exists?).and_return(false)
    allow(client).to receive(:create_post) { |post, status:| {"id" => "x", "slug" => post.slug} }

    result = importer.import(limit: nil, status: "draft")

    expect(result.succeeded).to eq(7)
    expect(result.skipped).to eq(0)
    expect(result.failed).to eq([])
    expect(client).to have_received(:create_post).exactly(7).times
  end

  it "skips episodes already in Ghost, so a re-run is safe" do
    allow(client).to receive(:post_exists?).and_return(true)
    allow(client).to receive(:create_post)

    result = importer.import(limit: nil, status: "draft")

    expect(result.succeeded).to eq(0)
    expect(result.skipped).to eq(7)
    expect(client).not_to have_received(:create_post)
  end

  it "honours the limit, taking newest first" do
    allow(client).to receive(:post_exists?).and_return(false)
    allow(client).to receive(:create_post) { |post, status:| {"id" => "x", "slug" => post.slug} }

    importer.import(limit: 2, status: "draft")

    expect(client).to have_received(:create_post)
      .with(having_attributes(title: a_string_including("Group of Death: Episode 10")), status: "draft")
  end

  it "passes the requested status through" do
    allow(client).to receive(:post_exists?).and_return(false)
    allow(client).to receive(:create_post) { |post, status:| {"id" => "x", "slug" => post.slug} }

    importer.import(limit: 1, status: "published")

    expect(client).to have_received(:create_post).with(anything, status: "published")
  end

  it "counts a create as succeeded when the returned slug matches what was requested" do
    allow(client).to receive(:post_exists?).and_return(false)
    allow(client).to receive(:create_post).and_return({"id" => "x", "slug" => "group-of-death-episode-10-aftermath"})

    result = importer.import(limit: 1, status: "draft")

    expect(result.succeeded).to eq(1)
    expect(result.failed).to eq([])
  end

  it "records slug drift from Ghost as a failure rather than a success, so page-slug collisions surface" do
    allow(client).to receive(:post_exists?).and_return(false)
    allow(client).to receive(:create_post).and_return({"id" => "x", "slug" => "group-of-death-episode-10-aftermath-2"})

    result = importer.import(limit: 1, status: "draft")

    expect(result.succeeded).to eq(0)
    expect(result.failed.size).to eq(1)
    expect(result.failed.first.first).to eq("group-of-death-episode-10-aftermath")
    expect(result.failed.first.last).to include("group-of-death-episode-10-aftermath-2")
  end

  it "records a failure rather than raising when create_post returns nil, and keeps going" do
    allow(client).to receive(:post_exists?).and_return(false)
    allow(client).to receive(:create_post).and_return(nil)

    result = importer.import(limit: 2, status: "draft")

    expect(result.succeeded).to eq(0)
    expect(result.failed.size).to eq(2)
    expect(client).to have_received(:create_post).twice
  end

  it "records a failure and keeps going rather than aborting the run" do
    allow(client).to receive(:post_exists?).and_return(false)
    allow(client).to receive(:create_post).and_raise(GhostClient::Error, "boom")

    result = importer.import(limit: 2, status: "draft")

    expect(result.succeeded).to eq(0)
    expect(result.failed.size).to eq(2)
    expect(result.failed.first.last).to include("boom")
  end

  it "does not swallow a programming error as an episode failure — it must propagate, not disappear into the summary" do
    allow(client).to receive(:post_exists?).and_return(false)
    allow(client).to receive(:create_post).and_raise(NoMethodError, "undefined method `foo' for nil")

    expect { importer.import(limit: 2, status: "draft") }.to raise_error(NoMethodError)
  end

  describe "network resilience (end-to-end through a real GhostClient)" do
    let(:admin_url) { "https://example.ghost.io" }
    let(:key) { "6413bfa26a4a1a00013d1c1c:9f3ba2ae1c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f" }
    # delay: 0 disables inter-request pacing — these tests assert on
    # per-episode outcomes, not on pacing, and would otherwise sleep for
    # real between the several requests each example makes.
    let(:real_client) { GhostClient.new(admin_url: admin_url, key: key, delay: 0) }
    subject(:importer) { described_class.new(client: real_client, episodes: episodes, transformer: transformer) }

    # Silences the retry-status line GhostClient now prints before a backoff
    # sleep — not under test here, and would otherwise spray stdout.
    before { allow(real_client).to receive(:log) }

    it "records a transient network error on one episode as a failure and continues to the next" do
      stub_request(:get, %r{#{admin_url}/ghost/api/admin/posts/slug/})
        .to_return(status: 404, body: "{}")

      call_count = 0
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return do |request|
          call_count += 1
          raise Errno::ECONNRESET if call_count == 1

          slug = JSON.parse(request.body)["posts"].first["slug"]
          {status: 201, body: JSON.generate({posts: [{id: "x", slug: slug}]})}
        end

      result = importer.import(limit: 2, status: "draft")

      first_slug = transformer.call(episodes.first).slug

      expect(result.succeeded).to eq(1)
      expect(result.failed.size).to eq(1)
      expect(result.failed.first.first).to eq(first_slug)
      expect(result.failed.first.last).to match(/ECONNRESET/)
    end

    it "survives find_by_tag hitting Ghost Pro's edge rate limit (459) instead of raising out of publish_all" do
      call_count = 0
      stub_request(:get, %r{#{admin_url}/ghost/api/admin/posts/\?})
        .to_return do |_request|
          call_count += 1
          if call_count == 1
            {status: 459, body: "", headers: {"Retry-After" => "0"}}
          else
            {status: 200, body: '{"posts":[],"meta":{"pagination":{"pages":1}}}'}
          end
        end

      expect { importer.publish_all }.not_to raise_error
    end
  end

  describe "#publish_all" do
    it "publishes each imported post with its own original date" do
      allow(client).to receive(:find_by_tag).with("hash-podcast").and_return([
        {"id" => "a", "slug" => "group-of-death-episode-10-aftermath",
         "status" => "draft", "updated_at" => "2026-08-03T10:00:00.000Z"}
      ])
      allow(client).to receive(:publish).and_return({"id" => "a"})

      result = importer.publish_all

      expect(result.succeeded).to eq(1)
      expect(client).to have_received(:publish).with(
        id: "a", updated_at: "2026-08-03T10:00:00.000Z",
        published_at: Time.utc(2026, 7, 20, 22, 24, 47)
      )
    end

    it "leaves already-published posts alone" do
      allow(client).to receive(:find_by_tag).and_return([
        {"id" => "a", "slug" => "group-of-death-episode-10-aftermath",
         "status" => "published", "updated_at" => "x"}
      ])
      allow(client).to receive(:publish)

      expect(importer.publish_all.skipped).to eq(1)
      expect(client).not_to have_received(:publish)
    end

    it "skips a Ghost post whose slug is not in the feed" do
      allow(client).to receive(:find_by_tag).and_return([
        {"id" => "z", "slug" => "hand-written-article", "status" => "draft", "updated_at" => "x"}
      ])
      allow(client).to receive(:publish)

      expect(importer.publish_all.skipped).to eq(1)
      expect(client).not_to have_received(:publish)
    end

    it "honours a limit, publishing only the newest N episodes so --publish --limit is safe on a live blog" do
      allow(client).to receive(:find_by_tag).and_return([
        {"id" => "a", "slug" => "group-of-death-episode-10-aftermath",
         "status" => "draft", "updated_at" => "2026-08-03T10:00:00.000Z"},
        {"id" => "b", "slug" => "angry-sabri-middlesbrough-2-2-nottingham-forest-mini-match-report",
         "status" => "draft", "updated_at" => "2026-08-03T10:00:00.000Z"}
      ])
      allow(client).to receive(:publish).and_return({"id" => "a"})

      result = importer.publish_all(limit: 1)

      expect(result.succeeded).to eq(1)
      expect(result.skipped).to eq(1)
      expect(client).to have_received(:publish).once
      expect(client).to have_received(:publish).with(hash_including(id: "a"))
    end
  end

  describe "#dry_run" do
    it "writes generated HTML to disk and contacts Ghost for nothing" do
      dir = "tmp/dry-run-spec"
      FileUtils.rm_rf(dir)

      result = importer.dry_run(limit: 3, dir: dir)

      expect(result.succeeded).to eq(3)
      expect(Dir["#{dir}/*.html"].size).to eq(3)
      expect(File.read(Dir["#{dir}/*.html"].first)).to include("<audio")
    end
  end
end
