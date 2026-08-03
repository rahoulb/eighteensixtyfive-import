require "spec_helper"
require "open3"

# Exercises the real bin/import CLI as a subprocess. Only the option-parsing
# behaviour that must fail fast, before any Ghost credentials are needed or
# any network call is made — so this stays fast and needs no stubbing.
RSpec.describe "bin/import --status validation" do
  let(:root) { File.expand_path("..", __dir__) }

  it "aborts with a clear message and non-zero exit for an unrecognised --status" do
    stdout, stderr, status = Open3.capture3(
      "bundle", "exec", "ruby", "bin/import",
      "--status", "wibble", "--dry-run", "--limit", "1",
      chdir: root
    )

    expect(status).not_to be_success
    expect(stdout + stderr).to match(/--status/).and match(/draft/).and match(/published/)
  end

  it "still runs --dry-run for an explicit --status published" do
    _stdout, stderr, status = Open3.capture3(
      "bundle", "exec", "ruby", "bin/import",
      "--status", "published", "--dry-run", "--limit", "1",
      chdir: root
    )

    expect(status).to be_success, stderr
  end
end

RSpec.describe "bin/import --delay" do
  let(:root) { File.expand_path("..", __dir__) }

  it "accepts a float --delay and still runs --dry-run, contacting Ghost for nothing" do
    _stdout, stderr, status = Open3.capture3(
      "bundle", "exec", "ruby", "bin/import",
      "--delay", "0.1", "--dry-run", "--limit", "1",
      chdir: root
    )

    expect(status).to be_success, stderr
  end

  it "aborts with a clear message and non-zero exit for a non-numeric --delay" do
    stdout, stderr, status = Open3.capture3(
      "bundle", "exec", "ruby", "bin/import",
      "--delay", "soon", "--dry-run", "--limit", "1",
      chdir: root
    )

    expect(status).not_to be_success
    expect(stdout + stderr).to match(/delay/i)
  end

  it "aborts with a clear message and non-zero exit for a negative --delay, so pacing cannot be silently disabled" do
    stdout, stderr, status = Open3.capture3(
      "bundle", "exec", "ruby", "bin/import",
      "--delay", "-1", "--dry-run", "--limit", "1",
      chdir: root
    )

    expect(status).not_to be_success
    expect(stdout + stderr).to match(/--delay/).and match(/negative/i)
  end

  it "allows an explicit --delay 0 as an opt-out of pacing" do
    _stdout, stderr, status = Open3.capture3(
      "bundle", "exec", "ruby", "bin/import",
      "--delay", "0", "--dry-run", "--limit", "1",
      chdir: root
    )

    expect(status).to be_success, stderr
  end
end
