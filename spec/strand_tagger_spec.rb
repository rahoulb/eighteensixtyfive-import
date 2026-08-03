require "spec_helper"

RSpec.describe StrandTagger do
  it "recognises a match report" do
    expect(described_class.tags_for("Bournemouth 1-1 Nottingham Forest: The 1865 Premier League Match Report"))
      .to eq(["Match Report"])
  end

  it "recognises named strands" do
    expect(described_class.tags_for("The Forest Family: YATESY'S ESPRESSO BAR, 24th March 2026"))
      .to eq(["Yatesy's Espresso Bar"])
    expect(described_class.tags_for("Group of Death: Episode 3 - Croatia"))
      .to eq(["Group of Death"])
    expect(described_class.tags_for("Whimper, not a bang: Forest Ramble Podcast, July 2020"))
      .to eq(["Forest Ramble"])
  end

  it "matches Friday Five in both its spellings" do
    expect(described_class.tags_for("The 1865 Friday 5: Nottingham Forest News, 14th March 2025"))
      .to eq(["Friday Five"])
    expect(described_class.tags_for("The 1865 Friday Five: 22nd December 2023"))
      .to eq(["Friday Five"])
  end

  it "is case insensitive" do
    expect(described_class.tags_for("football terrorists part 1")).to eq(["Football Terrorists"])
  end

  it "can return more than one strand" do
    tags = described_class.tags_for("Forest v Derby Preview and the last Match Report")
    expect(tags).to contain_exactly("Match Report", "Preview")
  end

  it "returns no tags rather than guessing when nothing matches" do
    expect(described_class.tags_for("Trevor Francis and Chris Bart-Williams: an 1865 tribute")).to eq([])
  end
end
