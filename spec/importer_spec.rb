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
