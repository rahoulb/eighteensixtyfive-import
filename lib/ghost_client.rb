require "net/http"
require "json"
require "jwt"
require "uri"
require "openssl"

# Thin Ghost Admin API client. Knows nothing about podcasts.
#
# Authenticates with a staff access token — the account is on a pre-release
# plan where custom integrations are unavailable, and staff tokens are the
# supported alternative. Tokens are minted per request with a 5-minute
# expiry, so a long run cannot die of token expiry part-way through.
class GhostClient
  Error = Class.new(StandardError)

  API_VERSION = "v5.0"
  TOKEN_TTL = 300
  MAX_RETRIES = 5

  # Ghost Admin API calls are small JSON round-trips, not uploads — a live
  # request completes in well under a second. 10s/30s catches a genuinely
  # hung socket long before the Net::HTTP default of 60s each, without being
  # so tight that a slow-but-alive connection gets killed mid-run.
  OPEN_TIMEOUT_SECONDS = 10
  READ_TIMEOUT_SECONDS = 30

  # Statuses worth a backoff-and-retry rather than an immediate failure:
  # 429 is Ghost's own rate limit; 502/503/504 are edge/upstream wobbles
  # that are typically transient under load, not real errors.
  RETRYABLE_STATUSES = [429, 502, 503, 504].freeze

  # Raw exceptions Net::HTTP can raise for a transient network condition.
  # Deliberately narrow: anything not in this list (NoMethodError and
  # friends) must keep propagating as a programming error, not get folded
  # into a per-episode failure.
  NETWORK_ERRORS = [
    Errno::ECONNRESET,
    Net::OpenTimeout,
    Net::ReadTimeout,
    SocketError,
    OpenSSL::SSL::SSLError
  ].freeze

  def initialize(admin_url:, key:)
    @admin_url = admin_url.chomp("/")
    @key = key
  end

  def post_exists?(slug)
    response = request(Net::HTTP::Get, "/posts/slug/#{slug}/")
    case response.code.to_i
    when 200 then true
    when 404 then false
    else raise Error, "unexpected #{response.code} looking up #{slug}: #{response.body}"
    end
  end

  def create_post(ghost_post, status:)
    body = {posts: [{
      title: ghost_post.title,
      slug: ghost_post.slug,
      html: ghost_post.html,
      status: status,
      published_at: iso8601(ghost_post.published_at),
      custom_excerpt: ghost_post.custom_excerpt,
      tags: ghost_post.tag_names.map { |name| {name: name} }
    }]}

    parse(request(Net::HTTP::Post, "/posts/?source=html", body)).fetch("posts").first
  end

  # Publishes with the episode's real date. Ghost only emails members when a
  # newsletter parameter is supplied, so this is silent by construction.
  def publish(id:, updated_at:, published_at:)
    body = {posts: [{
      status: "published",
      published_at: iso8601(published_at),
      updated_at: updated_at
    }]}

    parse(request(Net::HTTP::Put, "/posts/#{id}/", body)).fetch("posts").first
  end

  def find_by_tag(tag)
    posts = []
    page = 1
    order = URI.encode_www_form_component("id desc")
    loop do
      response = parse(request(Net::HTTP::Get, "/posts/?filter=tag:#{tag}&limit=100&page=#{page}&order=#{order}"))
      posts.concat(response.fetch("posts", []))
      pages = response.dig("meta", "pagination", "pages").to_i
      break if page >= pages

      page += 1
    end
    posts
  end

  private

  # Retries on 429 and transient upstream errors (502/503/504) with
  # exponential backoff. Ghost documents no rate limit for bulk creation, so
  # this is precautionary rather than tuned.
  def request(verb, path, body = nil)
    (0..MAX_RETRIES).each do |attempt|
      response = send_once(verb, path, body)
      return response unless RETRYABLE_STATUSES.include?(response.code.to_i) && attempt < MAX_RETRIES

      sleep(backoff_seconds(response, attempt))
    end
  end

  def send_once(verb, path, body)
    uri = URI("#{@admin_url}/ghost/api/admin#{path}")
    req = verb.new(uri)
    req["Authorization"] = "Ghost #{token}"
    req["Accept-Version"] = API_VERSION
    req["Content-Type"] = "application/json"
    req.body = JSON.generate(body) if body

    Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https",
      open_timeout: OPEN_TIMEOUT_SECONDS, read_timeout: READ_TIMEOUT_SECONDS) do |http|
      http.request(req)
    end
  rescue *NETWORK_ERRORS => e
    raise Error, "network error calling Ghost (#{e.class}): #{e.message}"
  end

  # Honours Retry-After when Ghost sends one, otherwise backs off 0.2s, 0.4s…
  def backoff_seconds(response, attempt)
    retry_after = response["Retry-After"]
    retry_after ? retry_after.to_f : 0.2 * (2**attempt)
  end

  def parse(response)
    unless response.code.to_i.between?(200, 299)
      messages = begin
        JSON.parse(response.body).fetch("errors", []).map { |e| e["message"] }.join("; ")
      rescue JSON::ParserError
        response.body.to_s[0, 200]
      end
      raise Error, "Ghost #{response.code}: #{messages}"
    end

    JSON.parse(response.body)
  end

  def token
    id, secret = @key.split(":")
    now = Time.now.to_i
    JWT.encode(
      {iat: now, exp: now + TOKEN_TTL, aud: "/admin/"},
      [secret].pack("H*"),
      "HS256",
      {kid: id, typ: "JWT", alg: "HS256"}
    )
  end

  def iso8601(time)
    time.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
  end
end
