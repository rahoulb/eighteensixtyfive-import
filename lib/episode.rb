# One item from the podcast RSS feed. Knows nothing about Ghost.
Episode = Struct.new(
  :guid,
  :title,
  :published_at,
  :description,
  :content_html,
  :audio_url,
  :duration_seconds
)
