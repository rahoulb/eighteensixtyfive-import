require "spec_helper"

RSpec.describe FeedParser do
  subject(:parser) { FeedParser.new("spec/fixtures/feed_sample.xml") }

  it "parses every item in the feed" do
    expect(parser.episodes.size).to eq(7)
  end

  it "orders episodes newest first" do
    dates = parser.episodes.map(&:published_at)
    expect(dates).to eq(dates.sort.reverse)
  end

  it "extracts the core fields of an episode" do
    episode = parser.episodes.first

    expect(episode.title).to eq("Group of Death: Episode 10 - Aftermath")
    expect(episode.guid).to eq("502023f2-8489-11f1-82ea-2f9b81dc57f5")
    expect(episode.duration_seconds).to eq(1711)
    expect(episode.audio_url).to eq("https://pscrb.fm/rss/p/traffic.megaphone.fm/COMG9234764424.mp3")
  end

  it "parses pubDate into a Time" do
    expect(parser.episodes.first.published_at).to eq(Time.utc(2026, 7, 20, 22, 24, 47))
  end

  it "prefers content:encoded over description for the body" do
    episode = parser.episodes.first
    expect(episode.content_html).to include("<p>")
    expect(episode.description).not_to include("<p>")
  end

  it "keeps the enclosure URL verbatim including any query string" do
    oldest = parser.episodes.last
    expect(oldest.audio_url).to end_with(".mp3?updated=1644843724")
  end

  it "handles an episode with no <link> element" do
    episode = parser.episodes.find { |e| e.guid == "2c0b419c-f2c1-11ee-af8e-cf966f27d911" }
    expect(episode).not_to be_nil
    expect(episode.title).to include("Friday Five")
  end
end
