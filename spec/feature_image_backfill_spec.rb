require "spec_helper"

RSpec.describe FeatureImageBackfill do
  let(:client) { instance_double(GhostClient) }
  let(:catalogue) { [FeatureImage.new("europa.jpg", "The view from the Trent End")] }
  let(:backfill) { described_class.new(client: client, catalogue: catalogue, dir: "data/images") }

  def post(slug, feature_image: nil, id: "id-#{slug}", updated_at: "2026-08-03T12:00:00.000Z")
    {"id" => id, "slug" => slug, "updated_at" => updated_at, "feature_image" => feature_image}
  end

  before { allow(backfill).to receive(:puts) }

  describe "#run" do
    it "sets the image, alt text and caption on a post that has none" do
      allow(client).to receive(:find_by_tag).with("hash-podcast").and_return([post("an-episode")])
      allow(client).to receive(:upload_image).and_return("https://cdn/europa.jpg")

      expect(client).to receive(:update_post).with(
        id: "id-an-episode",
        updated_at: "2026-08-03T12:00:00.000Z",
        fields: {
          feature_image: "https://cdn/europa.jpg",
          feature_image_alt: "The view from the Trent End",
          feature_image_caption: "The view from the Trent End"
        }
      )

      expect(backfill.run.succeeded).to eq(1)
    end

    it "leaves a post that already has a feature image alone" do
      allow(client).to receive(:find_by_tag).and_return([post("hand-picked", feature_image: "https://cdn/logo.png")])

      expect(client).not_to receive(:update_post)
      expect(client).not_to receive(:upload_image)

      result = backfill.run
      expect(result.succeeded).to eq(0)
      expect(result.skipped).to eq(1)
    end

    it "uploads each image once, however many posts use it" do
      allow(client).to receive(:find_by_tag).and_return([post("one"), post("two"), post("three")])
      allow(client).to receive(:update_post)

      expect(client).to receive(:upload_image).once.and_return("https://cdn/europa.jpg")

      expect(backfill.run.succeeded).to eq(3)
    end

    it "records a failed post and carries on with the rest" do
      allow(client).to receive(:find_by_tag).and_return([post("bad"), post("good")])
      allow(client).to receive(:upload_image).and_return("https://cdn/europa.jpg")
      allow(client).to receive(:update_post).with(hash_including(id: "id-bad"))
        .and_raise(GhostClient::Error, "Ghost 409: conflict")
      allow(client).to receive(:update_post).with(hash_including(id: "id-good"))

      result = backfill.run

      expect(result.succeeded).to eq(1)
      expect(result.failed).to eq([["bad", "Ghost 409: conflict"]])
    end

    it "honours a limit" do
      allow(client).to receive(:find_by_tag).and_return([post("one"), post("two"), post("three")])
      allow(client).to receive(:upload_image).and_return("https://cdn/europa.jpg")

      expect(client).to receive(:update_post).once

      expect(backfill.run(limit: 1).succeeded).to eq(1)
    end

    it "uploads nothing when every post already has an image" do
      allow(client).to receive(:find_by_tag).and_return([post("done", feature_image: "https://cdn/logo.png")])

      expect(client).not_to receive(:upload_image)

      expect(backfill.run.skipped).to eq(1)
    end
  end

  describe "uploading" do
    let(:catalogue) do
      [FeatureImage.new("europa.jpg", "The view from the Trent End"),
        FeatureImage.new("mist.jpg", "The Mist rolling in from the Trent")]
    end

    it "uploads only the images the selected posts actually need" do
      # A --limit 2 smoke test must not push the whole catalogue into the
      # media library on its way to touching two posts.
      chosen = FeatureImages.for_slug("only-one", catalogue: catalogue)
      allow(client).to receive(:find_by_tag).and_return([post("only-one")])
      allow(client).to receive(:update_post)

      expect(client).to receive(:upload_image).with("data/images/#{chosen.filename}").once
        .and_return("https://cdn/#{chosen.filename}")

      backfill.run
    end

    context "with a cache file" do
      let(:cache_path) { File.join(Dir.mktmpdir, "uploaded-images.json") }
      let(:backfill) do
        described_class.new(client: client, catalogue: catalogue, dir: "data/images", cache_path: cache_path)
      end

      after { FileUtils.rm_rf(File.dirname(cache_path)) }

      it "reuses a URL from a previous run instead of uploading again" do
        image = FeatureImages.for_slug("an-episode", catalogue: catalogue)
        File.write(cache_path, JSON.generate({image.filename => "https://cdn/already-there.jpg"}))
        allow(client).to receive(:find_by_tag).and_return([post("an-episode")])

        expect(client).not_to receive(:upload_image)
        expect(client).to receive(:update_post)
          .with(hash_including(fields: hash_including(feature_image: "https://cdn/already-there.jpg")))

        backfill.run
      end

      it "records what it uploaded, so the next run can reuse it" do
        image = FeatureImages.for_slug("an-episode", catalogue: catalogue)
        allow(client).to receive(:find_by_tag).and_return([post("an-episode")])
        allow(client).to receive(:update_post)
        allow(client).to receive(:upload_image).and_return("https://cdn/fresh.jpg")

        backfill.run

        expect(JSON.parse(File.read(cache_path))).to eq({image.filename => "https://cdn/fresh.jpg"})
      end

      it "uploads afresh when the cache file is corrupt rather than crashing" do
        File.write(cache_path, "not json {{{")
        allow(client).to receive(:find_by_tag).and_return([post("an-episode")])
        allow(client).to receive(:update_post)

        expect(client).to receive(:upload_image).and_return("https://cdn/fresh.jpg")

        expect(backfill.run.succeeded).to eq(1)
      end
    end
  end

  describe "#plan" do
    it "reports the assignment without uploading or writing" do
      allow(client).to receive(:find_by_tag).and_return([post("one"), post("two", feature_image: "https://cdn/x.png")])

      expect(client).not_to receive(:upload_image)
      expect(client).not_to receive(:update_post)

      expect(backfill.plan).to eq([["one", "europa.jpg"]])
    end
  end
end
