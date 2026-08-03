# The shape Ghost's Admin API wants, independent of how we talk to it.
GhostPost = Struct.new(
  :title,
  :slug,
  :html,
  :published_at,
  :custom_excerpt,
  :tag_names
)
