require "spec_helper"

RSpec.describe EpisodeTransformer do
  let(:episodes) { FeedParser.new("spec/fixtures/feed_sample.xml").episodes }
  let(:slug_builder) { SlugBuilder.new(episodes) }
  subject(:transformer) { described_class.new(slug_builder) }

  def transform(fragment)
    transformer.call(episodes.find { |e| e.title.include?(fragment) })
  end

  it "puts the audio player inside a Ghost HTML card so conversion cannot mangle it" do
    html = transform("Group of Death: Episode 10").html

    expect(html).to start_with("<!--kg-card-begin: html-->")
    expect(html).to include('<audio controls preload="none"')
    expect(html).to include('src="https://pscrb.fm/rss/p/traffic.megaphone.fm/COMG9234764424.mp3"')
    expect(html).to include("<!--kg-card-end: html-->")
  end

  it "renders duration in minutes under an hour" do
    expect(transform("Group of Death: Episode 10").html).to include("28 min")
  end

  it "renders duration in hours and minutes at or over an hour" do
    episode = Episode.new(
      title: "Long one", published_at: Time.utc(2024, 1, 1),
      description: "x", content_html: "<p>x</p>",
      audio_url: "https://example.com/a.mp3", duration_seconds: 6000
    )
    html = described_class.new(SlugBuilder.new([episode])).call(episode).html
    expect(html).to include("1 hr 40 min")
  end

  it "strips the ad-choices boilerplate from the show notes" do
    html = transform("Group of Death: Episode 10").html
    expect(html).not_to include("Learn more about your ad choices")
    expect(html).not_to include("podcastchoices.com")
  end

  it "keeps the real show notes after the player card" do
    html = transform("Angry Sabri").html
    expect(html).to include("Lewis Grabban")
  end

  it "strips the boilerplate from the excerpt and truncates at a word boundary" do
    excerpt = transform("Angry Sabri").custom_excerpt

    expect(excerpt).not_to include("Learn more about your ad choices")
    expect(excerpt.length).to be <= 250
    expect(excerpt).not_to end_with(" ")
  end

  it "carries the publication date through unchanged" do
    expect(transform("Group of Death: Episode 10").published_at).to eq(Time.utc(2026, 7, 20, 22, 24, 47))
  end

  it "tags with year, strand and the internal marker" do
    tags = transform("Group of Death: Episode 10").tag_names
    expect(tags).to contain_exactly("2026", "Group of Death", "#podcast")
  end

  it "still tags year and marker when no strand matches" do
    episode = Episode.new(
      title: "Something unmatched", published_at: Time.utc(2021, 5, 4),
      description: "x", content_html: "<p>x</p>",
      audio_url: "https://example.com/a.mp3", duration_seconds: 600
    )
    post = described_class.new(SlugBuilder.new([episode])).call(episode)
    expect(post.tag_names).to contain_exactly("2021", "#podcast")
  end

  it "uses the collision-resolved slug" do
    posts = episodes.select { |e| e.title.start_with?("Bournemouth 1-1") }.map { |e| transformer.call(e) }
    expect(posts.map(&:slug)).to all(match(/\A20\d\d-bournemouth/))
  end
end
