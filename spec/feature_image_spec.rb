require "spec_helper"

RSpec.describe FeatureImages do
  describe ".for_slug" do
    it "always returns an image from the catalogue" do
      expect(described_class::CATALOGUE).to include(described_class.for_slug("anything"))
    end

    # A golden value. String#hash would satisfy every other example here while
    # returning a different image in every process — which would make a re-run
    # reshuffle the posts it had already set. Pinning one known mapping is what
    # catches a switch to a process-seeded hash.
    it "maps a known slug to a fixed image, stably across processes" do
      expect(described_class.for_slug("stable-check").filename).to eq("writeoff.jpg")
      expect(described_class.for_slug("nottingham-forest-1-0-derby-county").filename).to eq("europa.jpg")
    end

    it "spreads a realistic set of slugs across every image" do
      slugs = (1..500).map { |n| "nottingham-forest-#{n}-0-derby-county-match-report" }

      counts = slugs.group_by { |slug| described_class.for_slug(slug).filename }
        .transform_values(&:size)

      expect(counts.keys).to match_array(described_class::CATALOGUE.map(&:filename))
      expect(counts.values.min).to be > 50
    end
  end

  describe "the catalogue" do
    it "gives every image a non-empty description for use as alt text and caption" do
      described_class::CATALOGUE.each do |image|
        expect(image.description).to be_a(String)
        expect(image.description).not_to be_empty
      end
    end

    it "points at files that exist on disk" do
      described_class::CATALOGUE.each do |image|
        expect(File).to exist(image.path(described_class::DIR))
      end
    end

    it "keeps every image small enough to serve as a post card" do
      described_class::CATALOGUE.each do |image|
        size = File.size(image.path(described_class::DIR))
        expect(size).to be < 1_000_000, "#{image.filename} is #{size} bytes"
      end
    end
  end
end
