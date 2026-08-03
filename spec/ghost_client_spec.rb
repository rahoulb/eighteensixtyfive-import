require "spec_helper"

RSpec.describe GhostClient do
  let(:admin_url) { "https://example.ghost.io" }
  let(:key) { "6413bfa26a4a1a00013d1c1c:9f3ba2ae1c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0f" }
  # delay: 0 disables inter-request pacing for every test in this file that
  # isn't specifically about pacing — otherwise every request the shared
  # `client` makes would sleep for real. See "request pacing" below for
  # dedicated coverage of the feature itself.
  subject(:client) { described_class.new(admin_url: admin_url, key: key, delay: 0) }

  # Retries now print a line before each backoff sleep (see "logging while
  # backing off" below). Silenced by default so the many retry tests above
  # and below don't spray stdout with lines they aren't testing for —
  # the dedicated logging tests re-stub this locally to capture messages.
  before { allow(client).to receive(:log) }

  let(:ghost_post) do
    GhostPost.new(
      title: "Test Episode",
      slug: "test-episode",
      html: "<p>notes</p>",
      published_at: Time.utc(2024, 3, 1, 9, 0, 0),
      custom_excerpt: "A summary",
      tag_names: ["2024", "Match Report", "#podcast"]
    )
  end

  describe "#post_exists?" do
    it "is false when Ghost returns 404" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_return(status: 404, body: '{"errors":[]}')

      expect(client.post_exists?("test-episode")).to be(false)
    end

    it "is true when Ghost returns the post" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_return(status: 200, body: '{"posts":[{"id":"abc"}]}')

      expect(client.post_exists?("test-episode")).to be(true)
    end
  end

  describe "authentication" do
    it "sends a Ghost JWT and the API version header" do
      stub = stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .with(headers: {"Accept-Version" => "v5.0"})
        .to_return(status: 404, body: "{}")

      client.post_exists?("test-episode")

      expect(stub).to have_been_requested
    end

    it "signs the token with the hex-decoded secret and the key id as kid" do
      sent = nil
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .with { |req|
        sent = req.headers["Authorization"]
        true
      }
        .to_return(status: 404, body: "{}")

      client.post_exists?("test-episode")

      id, secret = key.split(":")
      payload, header = JWT.decode(sent.sub("Ghost ", ""), [secret].pack("H*"), true, algorithm: "HS256")

      expect(header["kid"]).to eq(id)
      expect(payload["aud"]).to eq("/admin/")
      expect(payload["exp"] - payload["iat"]).to eq(300)
    end
  end

  describe "#create_post" do
    it "posts to the source=html endpoint with the mapped payload" do
      stub = stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .with { |req|
          body = JSON.parse(req.body)["posts"].first
          body["title"] == "Test Episode" &&
            body["slug"] == "test-episode" &&
            body["html"] == "<p>notes</p>" &&
            body["status"] == "draft" &&
            body["published_at"] == "2024-03-01T09:00:00Z" &&
            body["custom_excerpt"] == "A summary" &&
            body["tags"] == [{"name" => "2024"}, {"name" => "Match Report"}, {"name" => "#podcast"}]
        }
        .to_return(status: 201, body: '{"posts":[{"id":"abc","updated_at":"2024-03-01T09:00:00.000Z"}]}')

      result = client.create_post(ghost_post, status: "draft")

      expect(stub).to have_been_requested
      expect(result["id"]).to eq("abc")
    end

    it "raises with the Ghost error message on failure" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return(status: 422, body: '{"errors":[{"message":"Validation error","context":"slug"}]}')

      expect { client.create_post(ghost_post, status: "draft") }
        .to raise_error(GhostClient::Error, /Validation error/)
    end

    it "retries after a 429 and succeeds" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 429, body: "{}", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      expect(client.create_post(ghost_post, status: "draft")["id"]).to eq("abc")
    end
  end

  describe "#publish" do
    it "sets status and the real published_at, sending updated_at for collision detection" do
      stub = stub_request(:put, "#{admin_url}/ghost/api/admin/posts/abc/")
        .with { |req|
          body = JSON.parse(req.body)["posts"].first
          body["status"] == "published" &&
            body["published_at"] == "2024-03-01T09:00:00Z" &&
            body["updated_at"] == "2024-03-02T10:00:00Z"
        }
        .to_return(status: 200, body: '{"posts":[{"id":"abc"}]}')

      client.publish(id: "abc", updated_at: "2024-03-02T10:00:00Z", published_at: Time.utc(2024, 3, 1, 9, 0, 0))

      expect(stub).to have_been_requested
    end

    it "never passes a newsletter parameter, so members are not emailed" do
      stub = stub_request(:put, "#{admin_url}/ghost/api/admin/posts/abc/")
        .to_return(status: 200, body: '{"posts":[{"id":"abc"}]}')

      client.publish(id: "abc", updated_at: "x", published_at: Time.utc(2024, 3, 1))

      expect(stub).to have_been_requested
      expect(a_request(:put, /newsletter/)).not_to have_been_made
    end
  end

  describe "#update_post" do
    it "sends the given fields plus updated_at, and returns the post" do
      stub = stub_request(:put, "#{admin_url}/ghost/api/admin/posts/abc/")
        .with { |req|
          body = JSON.parse(req.body)["posts"].first
          body["feature_image"] == "https://cdn/europa.jpg" &&
            body["feature_image_alt"] == "The view from the Trent End" &&
            body["updated_at"] == "2024-03-02T10:00:00Z"
        }
        .to_return(status: 200, body: '{"posts":[{"id":"abc","feature_image":"https://cdn/europa.jpg"}]}')

      returned = client.update_post(id: "abc", updated_at: "2024-03-02T10:00:00Z", fields: {
        feature_image: "https://cdn/europa.jpg",
        feature_image_alt: "The view from the Trent End"
      })

      expect(stub).to have_been_requested
      expect(returned["feature_image"]).to eq("https://cdn/europa.jpg")
    end

    it "never passes a newsletter parameter, so editing a published post is silent" do
      stub_request(:put, "#{admin_url}/ghost/api/admin/posts/abc/")
        .to_return(status: 200, body: '{"posts":[{"id":"abc"}]}')

      client.update_post(id: "abc", updated_at: "x", fields: {feature_image: "https://cdn/x.jpg"})

      expect(a_request(:put, /newsletter/)).not_to have_been_made
    end
  end

  describe "#upload_image" do
    let(:image) { File.expand_path("fixtures/tiny.jpg", __dir__) }

    it "posts the file as multipart and returns the URL Ghost assigns" do
      stub = stub_request(:post, "#{admin_url}/ghost/api/admin/images/upload/")
        .with { |req|
          req.headers["Content-Type"].start_with?("multipart/form-data") &&
            req.body.include?("filename=\"tiny.jpg\"") &&
            req.body.include?("image/jpeg") &&
            req.body.include?(File.binread(image)) &&
            req.body.include?("image") # the purpose field
        }
        .to_return(status: 201, body: '{"images":[{"url":"https://cdn/content/images/2026/08/tiny.jpg","ref":null}]}')

      expect(client.upload_image(image)).to eq("https://cdn/content/images/2026/08/tiny.jpg")
      expect(stub).to have_been_requested
    end

    it "still authenticates, even though the block owns the body" do
      stub = stub_request(:post, "#{admin_url}/ghost/api/admin/images/upload/")
        .with(headers: {"Accept-Version" => "v5.0"}) { |req| req.headers["Authorization"].start_with?("Ghost ") }
        .to_return(status: 201, body: '{"images":[{"url":"https://cdn/x.jpg"}]}')

      client.upload_image(image)

      expect(stub).to have_been_requested
    end

    it "rebuilds the body on a retry, so the replayed attempt is not empty" do
      bodies = []
      stub_request(:post, "#{admin_url}/ghost/api/admin/images/upload/")
        .with { |req|
          bodies << req.body
          true
        }
        .to_return({status: 459, body: ""},
          {status: 201, body: '{"images":[{"url":"https://cdn/x.jpg"}]}'})
      allow(client).to receive(:sleep)

      expect(client.upload_image(image)).to eq("https://cdn/x.jpg")
      expect(bodies.size).to eq(2)
      expect(bodies.last).to include(File.binread(image))
    end

    it "raises when Ghost rejects the upload" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/images/upload/")
        .to_return(status: 413, body: '{"errors":[{"message":"File is too large"}]}')

      expect { client.upload_image(image) }
        .to raise_error(GhostClient::Error, /413.*too large/)
    end
  end

  describe "#find_by_tag" do
    it "pages through all results" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/")
        .with(query: hash_including({"filter" => "tag:hash-podcast", "page" => "1"}))
        .to_return(status: 200, body: '{"posts":[{"id":"a"}],"meta":{"pagination":{"pages":2}}}')
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/")
        .with(query: hash_including({"filter" => "tag:hash-podcast", "page" => "2"}))
        .to_return(status: 200, body: '{"posts":[{"id":"b"}],"meta":{"pagination":{"pages":2}}}')

      expect(client.find_by_tag("hash-podcast").map { |p| p["id"] }).to eq(%w[a b])
    end

    it "orders by id descending, so a NULL published_at tie on drafts can't repeat or skip rows across pages" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/")
        .with(query: hash_including({"filter" => "tag:hash-podcast", "page" => "1", "order" => "id desc"}))
        .to_return(status: 200, body: '{"posts":[{"id":"a"}],"meta":{"pagination":{"pages":1}}}')

      expect(client.find_by_tag("hash-podcast").map { |p| p["id"] }).to eq(%w[a])
    end
  end

  describe "network errors" do
    it "wraps a raw connection error as a GhostClient::Error naming the underlying error" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_raise(Errno::ECONNRESET)

      expect { client.post_exists?("test-episode") }
        .to raise_error(GhostClient::Error, /ECONNRESET/)
    end

    it "wraps a read timeout as a GhostClient::Error" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_raise(Net::ReadTimeout)

      expect { client.post_exists?("test-episode") }
        .to raise_error(GhostClient::Error, /Net::ReadTimeout/)
    end

    it "wraps an SSL error as a GhostClient::Error" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_raise(OpenSSL::SSL::SSLError)

      expect { client.post_exists?("test-episode") }
        .to raise_error(GhostClient::Error, /OpenSSL::SSL::SSLError/)
    end

    it "does not wrap programming errors — they must propagate loudly, not become a per-episode failure" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_raise(NoMethodError.new("undefined method `foo' for nil"))

      expect { client.post_exists?("test-episode") }.to raise_error(NoMethodError)
    end

    it "sets explicit open and read timeouts, so a hung socket can't stall on the 60s default" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_return(status: 404, body: "{}")

      expect(Net::HTTP).to receive(:start)
        .with(anything, anything, hash_including(open_timeout: (be <= 60), read_timeout: (be <= 60)))
        .and_call_original

      client.post_exists?("test-episode")
    end
  end

  describe "retrying transient upstream errors" do
    it "retries after a 502 and succeeds, treating a Ghost Pro edge wobble like a 429" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 502, body: "", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      expect(client.create_post(ghost_post, status: "draft")["id"]).to eq("abc")
    end

    it "retries after a 503 and succeeds" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 503, body: "", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      expect(client.create_post(ghost_post, status: "draft")["id"]).to eq("abc")
    end

    it "retries after a 504 and succeeds" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 504, body: "", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      expect(client.create_post(ghost_post, status: "draft")["id"]).to eq("abc")
    end
  end

  # Ghost Pro's Fastly edge returns 459 (undocumented, empty body, no
  # Retry-After) when its own rate limiter trips — confirmed live against
  # eighteensixtyfive.ghost.io after a run that failed 394/539 imports with
  # exactly this status. It means "you are going too fast", not "something
  # glitched", so it needs a much longer backoff than a transient 502/503/504.
  describe "rate limiting (459 from Ghost Pro's edge)" do
    it "retries after a 459 and succeeds" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 459, body: "", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      expect(client.create_post(ghost_post, status: "draft")["id"]).to eq("abc")
    end

    it "honours Retry-After on a 459, exactly as it does for other retryable statuses" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 459, body: "", headers: {"Retry-After" => "5"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      delays = []
      allow(client).to receive(:sleep) { |seconds| delays << seconds }

      client.create_post(ghost_post, status: "draft")

      expect(delays).to eq([5.0])
    end

    it "backs off starting at RATE_LIMIT_BACKOFF_BASE_SECONDS when a 459 carries no Retry-After" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 459, body: ""},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      delays = []
      allow(client).to receive(:sleep) { |seconds| delays << seconds }

      client.create_post(ghost_post, status: "draft")

      expect(delays).to eq([GhostClient::RATE_LIMIT_BACKOFF_BASE_SECONDS])
    end

    it "backs off far less for a transient 502 with no Retry-After, so a rate limit is not treated like a wobble" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 502, body: ""},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      delays = []
      allow(client).to receive(:sleep) { |seconds| delays << seconds }

      client.create_post(ghost_post, status: "draft")

      expect(delays).to eq([GhostClient::TRANSIENT_BACKOFF_BASE_SECONDS])
      expect(delays.first).to be < GhostClient::RATE_LIMIT_BACKOFF_BASE_SECONDS
    end

    it "survives several consecutive 459s within the raised retry ceiling" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 459, body: "", headers: {"Retry-After" => "0"}},
          {status: 459, body: "", headers: {"Retry-After" => "0"}},
          {status: 459, body: "", headers: {"Retry-After" => "0"}},
          {status: 459, body: "", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      expect(client.create_post(ghost_post, status: "draft")["id"]).to eq("abc")
    end

    it "escalates the backoff through the full doubling sequence up to its cap, not just the first step" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return(
          {status: 459, body: ""},
          {status: 459, body: ""},
          {status: 459, body: ""},
          {status: 459, body: ""},
          {status: 459, body: ""},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'}
        )

      delays = []
      allow(client).to receive(:sleep) { |seconds| delays << seconds }

      client.create_post(ghost_post, status: "draft")

      expect(delays).to eq([30.0, 60.0, 120.0, 180.0, 180.0])
    end
  end

  # A rate-limited run can sleep up to RATE_LIMIT_BACKOFF_MAX_SECONDS (180s)
  # between attempts, and Importer only logs once an episode completes — so
  # without something printing during the wait, a backing-off run and a
  # hung one look identical from outside. One line before each sleep fixes
  # that.
  describe "logging while backing off" do
    it "logs the status, wait and attempt number before a rate-limit backoff" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 459, body: "", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      messages = []
      allow(client).to receive(:log) { |message| messages << message }

      client.create_post(ghost_post, status: "draft")

      expect(messages).to eq(["rate limited (459), retrying in 0s (attempt 1/#{GhostClient::MAX_RETRIES})"])
    end

    it "labels a transient upstream error differently from a rate limit" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 502, body: "", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      messages = []
      allow(client).to receive(:log) { |message| messages << message }

      client.create_post(ghost_post, status: "draft")

      expect(messages).to eq(["upstream error (502), retrying in 0s (attempt 1/#{GhostClient::MAX_RETRIES})"])
    end

    it "counts attempts up across repeated retries" do
      stub_request(:post, "#{admin_url}/ghost/api/admin/posts/?source=html")
        .to_return({status: 459, body: "", headers: {"Retry-After" => "0"}},
          {status: 459, body: "", headers: {"Retry-After" => "0"}},
          {status: 201, body: '{"posts":[{"id":"abc"}]}'})

      messages = []
      allow(client).to receive(:log) { |message| messages << message }

      client.create_post(ghost_post, status: "draft")

      expect(messages).to eq([
        "rate limited (459), retrying in 0s (attempt 1/#{GhostClient::MAX_RETRIES})",
        "rate limited (459), retrying in 0s (attempt 2/#{GhostClient::MAX_RETRIES})"
      ])
    end
  end

  # No pacing at all between requests was the root cause of the 459 storm
  # above: 539 episodes' worth of requests went out as fast as Ruby could
  # manage. This paces every request GhostClient sends, independent of any
  # retry backoff.
  describe "request pacing" do
    it "does not delay before a client's first request" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_return(status: 404, body: "{}")
      paced_client = described_class.new(admin_url: admin_url, key: key, delay: 5)

      expect(paced_client).not_to receive(:sleep)

      paced_client.post_exists?("test-episode")
    end

    it "delays by the configured amount before the second and later requests" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_return(status: 404, body: "{}")
      paced_client = described_class.new(admin_url: admin_url, key: key, delay: 5)
      delays = []
      allow(paced_client).to receive(:sleep) { |seconds| delays << seconds }

      paced_client.post_exists?("test-episode")
      paced_client.post_exists?("test-episode")
      paced_client.post_exists?("test-episode")

      expect(delays).to eq([5, 5])
    end

    it "defaults to DEFAULT_REQUEST_DELAY_SECONDS when no delay is configured" do
      stub_request(:get, "#{admin_url}/ghost/api/admin/posts/slug/test-episode/")
        .to_return(status: 404, body: "{}")
      default_client = described_class.new(admin_url: admin_url, key: key)
      delays = []
      allow(default_client).to receive(:sleep) { |seconds| delays << seconds }

      default_client.post_exists?("test-episode")
      default_client.post_exists?("test-episode")

      expect(delays).to eq([GhostClient::DEFAULT_REQUEST_DELAY_SECONDS])
    end
  end
end
