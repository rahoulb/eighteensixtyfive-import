require "nokogiri"

# Turns an Episode into a GhostPost. Pure: no I/O, no network, no clock.
#
# The audio player is wrapped in a Ghost HTML card. Ghost's html→lexical
# conversion is documented as lossy, and an <audio> element is exactly the
# sort of markup it would drop; the card comment guarantees passthrough.
class EpisodeTransformer
  INTERNAL_TAG = "#podcast"
  AD_BOILERPLATE = /Learn more about your ad choices\.?\s*Visit\s*podcastchoices\.com\/adchoices/i
  EXCERPT_LIMIT = 250

  def initialize(slug_builder)
    @slug_builder = slug_builder
  end

  def call(episode)
    GhostPost.new(
      title: episode.title,
      slug: @slug_builder.slug_for(episode),
      html: body_html(episode),
      published_at: episode.published_at,
      custom_excerpt: excerpt(episode),
      tag_names: tag_names(episode)
    )
  end

  private

  def body_html(episode)
    <<~HTML
      <!--kg-card-begin: html-->
      <audio controls preload="none" src="#{escape(episode.audio_url)}"></audio>
      <p class="episode-duration">#{duration(episode.duration_seconds)}</p>
      <!--kg-card-end: html-->

      #{show_notes(episode)}
    HTML
  end

  # Removes the ad-choices paragraph Megaphone appends to all 546 episodes,
  # plus the empty spacer paragraph that precedes it.
  def show_notes(episode)
    source = episode.content_html.empty? ? "<p>#{escape(episode.description)}</p>" : episode.content_html
    doc = Nokogiri::HTML.fragment(source)

    doc.css("p").each do |p|
      p.unlink if p.text.match?(AD_BOILERPLATE) || p.text.strip.empty?
    end

    doc.to_html.strip
  end

  def excerpt(episode)
    text = episode.description.gsub(AD_BOILERPLATE, "").gsub(/\s+/, " ").strip
    return text if text.length <= EXCERPT_LIMIT

    text[0, EXCERPT_LIMIT].sub(/\s\S*\z/, "").strip
  end

  def tag_names(episode)
    [episode.published_at.year.to_s] + StrandTagger.tags_for(episode.title) + [INTERNAL_TAG]
  end

  # Floor rather than round: a 1711s episode should read "28 min", not "29",
  # matching how podcast durations are conventionally displayed.
  def duration(seconds)
    minutes = seconds / 60
    return "#{minutes} min" if minutes < 60

    "#{minutes / 60} hr #{minutes % 60} min"
  end

  def escape(text)
    text.gsub("&", "&amp;").gsub('"', "&quot;").gsub("<", "&lt;").gsub(">", "&gt;")
  end
end
