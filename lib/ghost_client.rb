require "net/http"
require "json"
require "jwt"
require "uri"
require "openssl"
require "digest"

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

  # Raised from 5 to give a rate-limited request (see RATE_LIMIT_STATUSES)
  # a realistic chance to outlast an edge rate-limit window rather than
  # exhausting retries and being recorded as a failure. See
  # RATE_LIMIT_BACKOFF_* below for how long that can take in the worst case.
  MAX_RETRIES = 6

  # Ghost Admin API calls are small JSON round-trips, not uploads — a live
  # request completes in well under a second. 10s/30s catches a genuinely
  # hung socket long before the Net::HTTP default of 60s each, without being
  # so tight that a slow-but-alive connection gets killed mid-run.
  OPEN_TIMEOUT_SECONDS = 10
  READ_TIMEOUT_SECONDS = 30

  # Statuses that mean "you are going too fast", not "something glitched".
  # 429 is Ghost's own documented rate limit. 459 is undocumented: it's what
  # Ghost Pro's Fastly edge returns when its own rate limiter trips —
  # confirmed live (empty body, no Retry-After, "ghost-fastly: true" header)
  # after a run that failed 394/539 imports with exactly this status because
  # 459 wasn't retried at all. These get RATE_LIMIT_BACKOFF_* below, not the
  # short TRANSIENT_BACKOFF_BASE_SECONDS backoff.
  RATE_LIMIT_STATUSES = [429, 459].freeze

  # 502/503/504 are edge/upstream wobbles — typically transient under load,
  # not real errors, and gone again within seconds.
  TRANSIENT_STATUSES = [502, 503, 504].freeze

  RETRYABLE_STATUSES = (RATE_LIMIT_STATUSES + TRANSIENT_STATUSES).freeze

  # Backoff for a rate-limit status with no Retry-After header. Ghost Pro's
  # Fastly edge sends neither, so this has to be a guess long enough to
  # outlast an edge rate-limit window on its own: 30s, 60s, 120s, capped at
  # 180s so MAX_RETRIES attempts stay bounded (worst case ~12.5 minutes of
  # total sleep across one request) rather than growing unboundedly.
  RATE_LIMIT_BACKOFF_BASE_SECONDS = 30.0
  RATE_LIMIT_BACKOFF_MULTIPLIER = 2
  RATE_LIMIT_BACKOFF_MAX_SECONDS = 180.0

  # Backoff for a transient 502/503/504 with no Retry-After: 0.2s, 0.4s,
  # 0.8s... — unchanged from the original tuning, these clear in seconds.
  TRANSIENT_BACKOFF_BASE_SECONDS = 0.2

  # Minimum gap enforced between the *start* of consecutive HTTP requests
  # (see #pace!) — independent of, and in addition to, any retry backoff
  # above. There is no pacing before the very first request a client makes.
  #
  # 0.4s keeps a 1,078-request run (539 episodes x ~2 requests each) to
  # about 1,078 x 0.4s = 431s = ~7.2 minutes — comfortably "single digits"
  # for a one-off import — while running at roughly a third of the rate
  # that tripped Ghost Pro's edge limiter after ~300 unpaced requests (each
  # unpaced request costs a fresh TLS handshake plus round-trip, typically
  # well under 150ms against Ghost Pro, i.e. several requests/second).
  DEFAULT_REQUEST_DELAY_SECONDS = 0.4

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

  def initialize(admin_url:, key:, delay: DEFAULT_REQUEST_DELAY_SECONDS)
    @admin_url = admin_url.chomp("/")
    @key = key
    @delay = delay
    @paced = false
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
    update_post(id: id, updated_at: updated_at, fields: {
      status: "published",
      published_at: iso8601(published_at)
    })
  end

  # Sets arbitrary fields on an existing post. Ghost requires the post's
  # current updated_at as a collision check: send a stale one and it refuses
  # the edit rather than silently clobbering someone else's change.
  #
  # Silent for the same reason as #publish — no newsletter parameter, so no
  # member email, even on a published post.
  def update_post(id:, updated_at:, fields:)
    body = {posts: [fields.merge(updated_at: updated_at)]}

    parse(request(Net::HTTP::Put, "/posts/#{id}/", body)).fetch("posts").first
  end

  # Uploads an image to Ghost's own storage and returns its public URL.
  #
  # The body is built in full and re-read from disk on every attempt, rather
  # than streamed from an open handle: #request replays this block on a retry,
  # and a consumed IO would make the second attempt upload an empty file.
  # These images are a few hundred KB each, so holding one in memory is free.
  def upload_image(path, content_type: "image/jpeg")
    response = request(Net::HTTP::Post, "/images/upload/") do |req|
      body = multipart(File.basename(path), File.binread(path), content_type)
      req["Content-Type"] = "multipart/form-data; boundary=#{body.boundary}"
      req.body = body.payload
    end

    parse(response).fetch("images").first.fetch("url")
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

  Multipart = Struct.new(:boundary, :payload)

  # Builds a two-part form: the image, and Ghost's required "purpose" field.
  #
  # Hand-rolled rather than Net::HTTP#set_form, which streams from an IO — a
  # stream is consumed by the first attempt and would leave a retry sending
  # nothing. The boundary is derived from a digest of the file, which makes it
  # deterministic (so a test can assert on the body) while ruling out the one
  # way a fixed boundary can fail: appearing inside the binary it delimits.
  def multipart(filename, contents, content_type)
    boundary = "----1865Import#{Digest::SHA256.hexdigest(contents)[0, 24]}"

    payload = +"".b
    payload << "--#{boundary}\r\n".b
    payload << "Content-Disposition: form-data; name=\"file\"; filename=\"#{filename}\"\r\n".b
    payload << "Content-Type: #{content_type}\r\n\r\n".b
    payload << contents.b
    payload << "\r\n--#{boundary}\r\n".b
    payload << "Content-Disposition: form-data; name=\"purpose\"\r\n\r\n".b
    payload << "image".b
    payload << "\r\n--#{boundary}--\r\n".b

    Multipart.new(boundary: boundary, payload: payload)
  end

  # Retries on 429 and transient upstream errors (502/503/504) with
  # exponential backoff. Ghost documents no rate limit for bulk creation, so
  # this is precautionary rather than tuned.
  def request(verb, path, body = nil, &configure)
    (0..MAX_RETRIES).each do |attempt|
      response = send_once(verb, path, body, &configure)
      return response unless RETRYABLE_STATUSES.include?(response.code.to_i) && attempt < MAX_RETRIES

      wait = backoff_seconds(response, attempt)
      log_retry(response, attempt, wait)
      sleep(wait)
    end
  end

  # A block, when given, owns the request body and its Content-Type — that's
  # how #upload_image builds a multipart form instead of JSON. Auth and
  # Accept-Version are set either way, and it runs afresh on every retry so a
  # replayed attempt gets a complete body.
  def send_once(verb, path, body)
    pace!

    uri = URI("#{@admin_url}/ghost/api/admin#{path}")
    req = verb.new(uri)
    req["Authorization"] = "Ghost #{token}"
    req["Accept-Version"] = API_VERSION

    if block_given?
      yield req
    else
      req["Content-Type"] = "application/json"
      req.body = JSON.generate(body) if body
    end

    Net::HTTP.start(uri.hostname, uri.port, use_ssl: uri.scheme == "https",
      open_timeout: OPEN_TIMEOUT_SECONDS, read_timeout: READ_TIMEOUT_SECONDS) do |http|
      http.request(req)
    end
  rescue *NETWORK_ERRORS => e
    raise Error, "network error calling Ghost (#{e.class}): #{e.message}"
  end

  # Honours Retry-After when Ghost sends one. Otherwise a rate-limit status
  # (429/459) gets the long RATE_LIMIT_BACKOFF_* escalation; a transient
  # 502/503/504 gets the short TRANSIENT_BACKOFF_BASE_SECONDS escalation.
  def backoff_seconds(response, attempt)
    retry_after = response["Retry-After"]
    return retry_after.to_f if retry_after

    if RATE_LIMIT_STATUSES.include?(response.code.to_i)
      [RATE_LIMIT_BACKOFF_BASE_SECONDS * (RATE_LIMIT_BACKOFF_MULTIPLIER**attempt), RATE_LIMIT_BACKOFF_MAX_SECONDS].min
    else
      TRANSIENT_BACKOFF_BASE_SECONDS * (2**attempt)
    end
  end

  # Enforces the minimum gap between the start of consecutive requests. No
  # delay before a client's first request — pacing is between requests, not
  # a startup tax on single-request use (e.g. --check).
  def pace!
    sleep(@delay) if @paced && @delay.positive?
    @paced = true
  end

  # Prints one line before each backoff sleep. Without this, a rate-limited
  # run goes completely silent for however long the backoff runs — up to
  # RATE_LIMIT_BACKOFF_MAX_SECONDS (180s) per attempt, ~12.5 minutes
  # cumulative worst case — and Importer only logs once an episode
  # completes, so nothing else prints while a request is in flight. A
  # silent multi-minute run reads as hung, not as working.
  def log_retry(response, attempt, wait)
    status = response.code.to_i
    kind = RATE_LIMIT_STATUSES.include?(status) ? "rate limited" : "upstream error"
    log("#{kind} (#{status}), retrying in #{format_wait(wait)} (attempt #{attempt + 1}/#{MAX_RETRIES})")
  end

  def format_wait(seconds)
    "#{"%g" % seconds}s"
  end

  def log(message)
    puts message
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
