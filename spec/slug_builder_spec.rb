require "spec_helper"

RSpec.describe SlugBuilder do
  let(:episodes) { FeedParser.new("spec/fixtures/feed_sample.xml").episodes }
  subject(:builder) { SlugBuilder.new(episodes) }

  def episode_titled(fragment)
    episodes.find { |e| e.title.include?(fragment) }
  end

  it "slugifies a plain title" do
    episode = episode_titled("Group of Death: Episode 10")
    expect(builder.slug_for(episode)).to eq("group-of-death-episode-10-aftermath")
  end

  it "folds accented characters to ASCII" do
    episode = episode_titled("Vítor vanquished")
    expect(builder.slug_for(episode)).to start_with("vitor-vanquished")
  end

  it "drops apostrophes rather than turning them into hyphens" do
    episode = Episode.new(title: "Yatesy's Espresso Bar", published_at: Time.utc(2026, 1, 1))
    expect(SlugBuilder.new([episode]).slug_for(episode)).to eq("yatesys-espresso-bar")
  end

  it "prefixes the year when two episodes share a slug" do
    collisions = episodes.select { |e| e.title.start_with?("Bournemouth 1-1") }
    expect(collisions.size).to eq(2)

    slugs = collisions.map { |e| builder.slug_for(e) }
    expect(slugs).to contain_exactly(
      "2024-bournemouth-1-1-nottingham-forest-the-1865-premier-league-match-report",
      "2023-bournemouth-1-1-nottingham-forest-the-1865-premier-league-match-report"
    )
  end

  it "leaves non-colliding slugs unprefixed" do
    episode = episode_titled("Group of Death: Episode 10")
    expect(builder.slug_for(episode)).not_to start_with("2026-")
  end

  it "produces stable slugs across calls" do
    episode = episodes.first
    expect(builder.slug_for(episode)).to eq(builder.slug_for(episode))
  end

  it "truncates long titles at a hyphen boundary" do
    long = Episode.new(title: "a" * 100 + " " + "b" * 120, published_at: Time.now)
    slug = SlugBuilder.new([long]).slug_for(long)
    expect(slug.length).to be <= 180
    expect(slug).not_to end_with("-")
  end

  it "escalates to the full date when colliding episodes share a year but not a day" do
    a = Episode.new(guid: "guid-a", title: "Rivals Collide", published_at: Time.utc(2023, 5, 1))
    b = Episode.new(guid: "guid-b", title: "Rivals Collide", published_at: Time.utc(2023, 9, 1))
    same_year_builder = SlugBuilder.new([a, b])

    slugs = [same_year_builder.slug_for(a), same_year_builder.slug_for(b)]
    expect(slugs.uniq.size).to eq(2)
    expect(slugs).to contain_exactly(
      "2023-05-01-rivals-collide",
      "2023-09-01-rivals-collide"
    )
  end

  it "gives 3+ same-year colliding episodes distinct full-date slugs" do
    a = Episode.new(guid: "guid-a", title: "Multi Collide", published_at: Time.utc(2024, 3, 1))
    b = Episode.new(guid: "guid-b", title: "Multi Collide", published_at: Time.utc(2024, 6, 15))
    c = Episode.new(guid: "guid-c", title: "Multi Collide", published_at: Time.utc(2024, 11, 30))
    set = [a, b, c]
    same_year_builder = SlugBuilder.new(set)

    slugs = set.map { |e| same_year_builder.slug_for(e) }
    expect(slugs.uniq.size).to eq(3)
    expect(slugs).to contain_exactly(
      "2024-03-01-multi-collide",
      "2024-06-15-multi-collide",
      "2024-11-30-multi-collide"
    )
  end

  it "falls back to the guid ordinal when colliding episodes share the exact same full date" do
    a = Episode.new(guid: "guid-a", title: "Same Day Collide", published_at: Time.utc(2023, 5, 1))
    b = Episode.new(guid: "guid-b", title: "Same Day Collide", published_at: Time.utc(2023, 5, 1))
    same_date_builder = SlugBuilder.new([a, b])

    slugs = [same_date_builder.slug_for(a), same_date_builder.slug_for(b)]
    expect(slugs.uniq.size).to eq(2)
    expect(slugs).to all(start_with("2023-05-01-same-day-collide"))
    expect(slugs).to contain_exactly(
      "2023-05-01-same-day-collide-1",
      "2023-05-01-same-day-collide-2"
    )
  end

  it "produces identical slugs across separate builder instances, including a same-year collision" do
    a = Episode.new(guid: "guid-a", title: "Rivals Collide", published_at: Time.utc(2023, 5, 1))
    b = Episode.new(guid: "guid-b", title: "Rivals Collide", published_at: Time.utc(2023, 9, 1))
    set = [a, b]

    slugs_one = set.map { |e| SlugBuilder.new(set).slug_for(e) }
    slugs_two = set.map { |e| SlugBuilder.new(set).slug_for(e) }
    expect(slugs_one).to eq(slugs_two)
  end

  it "produces identical slugs across separate builder instances for the full-date branch" do
    a = Episode.new(guid: "guid-a", title: "Multi Collide", published_at: Time.utc(2024, 3, 1))
    b = Episode.new(guid: "guid-b", title: "Multi Collide", published_at: Time.utc(2024, 6, 15))
    c = Episode.new(guid: "guid-c", title: "Multi Collide", published_at: Time.utc(2024, 11, 30))
    set = [a, b, c]

    slugs_one = set.map { |e| SlugBuilder.new(set).slug_for(e) }
    slugs_two = set.map { |e| SlugBuilder.new(set).slug_for(e) }
    expect(slugs_one).to eq(slugs_two)
  end

  it "produces identical slugs across separate builder instances for the same-full-date ordinal branch" do
    a = Episode.new(guid: "guid-a", title: "Same Day Collide", published_at: Time.utc(2023, 5, 1))
    b = Episode.new(guid: "guid-b", title: "Same Day Collide", published_at: Time.utc(2023, 5, 1))
    set = [a, b]

    slugs_one = set.map { |e| SlugBuilder.new(set).slug_for(e) }
    slugs_two = set.map { |e| SlugBuilder.new(set).slug_for(e) }
    expect(slugs_one).to eq(slugs_two)
  end

  it "falls back to a non-empty slug for a non-ASCII-only title" do
    episode = Episode.new(guid: "guid-non-ascii", title: "日本語", published_at: Time.utc(2026, 1, 1))
    slug = SlugBuilder.new([episode]).slug_for(episode)
    expect(slug).not_to be_empty
    expect(slug).not_to end_with("-")
  end

  it "falls back to a non-empty slug for a punctuation-only title" do
    episode = Episode.new(guid: "guid-punctuation", title: "!!!", published_at: Time.utc(2026, 1, 1))
    slug = SlugBuilder.new([episode]).slug_for(episode)
    expect(slug).not_to be_empty
    expect(slug).not_to end_with("-")
  end
end
