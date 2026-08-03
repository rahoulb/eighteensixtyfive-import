# Maps an episode title to zero or more "strand" tags — the show's recurring
# segments. Deliberately conservative: a title matching no rule gets no tag,
# because a wrong tag is worse than a missing one.
module StrandTagger
  RULES = {
    "Match Report" => /match report/i,
    "Preview" => /\bpreview\b/i,
    "Forest Ramble" => /forest ramble/i,
    "Friday Five" => /friday\s*(five|5)\b/i,
    "Yatesy's Espresso Bar" => /yatesy'?s espresso bar/i,
    # "Festive Terrorists" is the Christmas edition of the same strand, not a
    # separate one — deliberately folded into this tag rather than split out.
    "Football Terrorists" => /football terrorists|festive terrorists/i,
    "Group of Death" => /group of death/i,
    # "Transfer Window Special" is a Podcast Special, not a separate strand.
    "Podcast Special" => /podcast special|transfer window special/i,
    "Season Review" => /season review/i,
    "1865 Meets" => /1865 meets/i
  }.freeze

  def self.tags_for(title)
    RULES.select { |_tag, pattern| title.match?(pattern) }.keys
  end
end
