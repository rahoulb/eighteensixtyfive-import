require "nokogiri"
require "time"

# Reads a podcast RSS file and returns Episode structs, newest first.
# Always reads from disk — never the network — so runs are reproducible.
class FeedParser
  def initialize(path)
    @doc = Nokogiri::XML(File.read(path))
  end

  def episodes
    @episodes ||= @doc.css("item").map { |item| build(item) }
      .sort_by(&:published_at).reverse
  end

  private

  def build(item)
    Episode.new(
      guid: text(item, "guid"),
      title: text(item, "title"),
      published_at: Time.rfc2822(text(item, "pubDate")).utc,
      description: text(item, "description"),
      content_html: namespaced(item, "encoded"),
      audio_url: item.at_css("enclosure")&.attr("url").to_s,
      duration_seconds: namespaced(item, "duration").to_i
    )
  end

  # Plain RSS elements are unnamespaced. Matching these by local-name would be
  # a bug: 404 items carry both <title> and <itunes:title>, and a local-name
  # match would take whichever came first in the document.
  def text(item, name)
    item.at_xpath("./#{name}")&.text.to_s.strip
  end

  # content:encoded and itunes:duration are namespaced and have no
  # unnamespaced twin, so local-name matching is safe for them.
  def namespaced(item, name)
    item.at_xpath("./*[local-name()='#{name}']")&.text.to_s.strip
  end
end
