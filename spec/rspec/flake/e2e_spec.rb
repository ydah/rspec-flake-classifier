# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "socket"
require "stringio"
require "timeout"
require "tmpdir"
require "webrick"
require "zlib"

RSpec.describe "rspec-flake-classifier E2E" do
  ROOT = File.expand_path("../../..", __dir__)
  BUNDLE_GEMFILE = File.join(ROOT, "Gemfile")

  def write_file(root, relative_path, content)
    path = File.join(root, relative_path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  def write_e2e_project(root, buildkite: false)
    FileUtils.mkdir_p(File.join(root, "state"))
    write_file(root, ".rspec", "--require ./spec/spec_helper\n")
    write_file(root, "lib/e2e_subject.rb", <<~'RUBY')
      # frozen_string_literal: true

      class E2ESubject
        def self.answer
          42
        end

        def self.root
          File.expand_path("..", __dir__)
        end
      end
    RUBY
    write_file(root, "spec/spec_helper.rb", spec_helper_source(buildkite: buildkite))
    write_file(root, "spec/e2e_spec.rb", <<~'RUBY')
      # frozen_string_literal: true

      RSpec.describe "published gem integrations" do
        it "runs production code under coverage" do
          require "e2e_subject"

          expect(E2ESubject.answer).to eq(42)
        end

        it "records classifier evidence from real probes" do
          require "e2e_subject"

          File.write(File.join(E2ESubject.root, "state", "marker.txt"), "created")
          if defined?(Buildkite::TestCollector) && Thread.current[:_buildkite_tags]
            Buildkite::TestCollector.tag_execution("fixture.example_tagged", "true")
          end

          expect(E2ESubject.answer).to eq(41), "Net::HTTP timed out while reading state/marker.txt"
        end
      end
    RUBY
  end

  def spec_helper_source(buildkite:)
    buildkite_setup = if buildkite
                        <<~'RUBY'
                          require "buildkite/test_collector"
                          Buildkite::TestCollector.configure(
                            hook: :rspec,
                            token: "e2e-token",
                            url: ENV.fetch("BUILDKITE_ANALYTICS_ENDPOINT"),
                            tracing_enabled: true,
                            tags: { "component" => "rspec-flake-classifier" }
                          )
                        RUBY
                      else
                        ""
                      end

    <<~RUBY
      # frozen_string_literal: true

      require "fileutils"
      require "json"

      root = File.expand_path("..", __dir__)
      $LOAD_PATH.unshift(File.join(root, "lib"))

      #{buildkite_setup}
      require "rspec/flake/classifier"
      require "rspec/flake/classifier/formatter"
      require "rspec/covers"
      require "rspec/hermetic"

      RSpec.configure do |config|
        config.disable_monkey_patching!
        config.expect_with(:rspec) { |expectations| expectations.syntax = :expect }

        RSpec::Covers.configure(config) do |covers|
          covers.root = root
          covers.production_paths = ["lib"]
          covers.report_path = File.join(root, "tmp", "rspec-covers.json")
          covers.risky = :report
          covers.undeclared = :ignore
          covers.validate_declarations = false
        end

        RSpec::Hermetic.configure(config) do |hermetic|
          hermetic.root_path = root
          hermetic.probes = [:filesystem, :resources]
          hermetic.filesystem_paths = ["state"]
          hermetic.filesystem_exclude_patterns = []
          hermetic.on_pollution = :report
          hermetic.candidate_report_path = nil
          hermetic.auto_reset = false
        end

        RSpec::FlakeClassifier.configure(config) do |flake|
          flake.store = File.join(root, "tmp", "flake-store")
          flake.deflaker = true
          flake.changed_lines_provider = -> { { "lib/unrelated.rb" => [1] } }
        end

        config.after(:suite) do
          summary = {
            "rspec_covers_version" => RSpec::Covers::VERSION,
            "rspec_hermetic_version" => RSpec::Hermetic::VERSION,
            "covers_examples" => RSpec::Covers.reporter.results.map do |result|
              {
                "id" => result.id,
                "executed_locations" => Array(result.executed_locations).map do |location|
                  location.respond_to?(:to_h) ? location.to_h : location
                end
              }
            end,
            "hermetic_records" => Array(RSpec::Hermetic.runner&.records).map do |record|
              {
                "example_id" => record.fetch(:example).id,
                "changes" => record.fetch(:changes).changes.map do |change|
                  { "probe" => change.probe.to_s, "key" => change.key.to_s }
                end
              }
            end
          }

          FileUtils.mkdir_p(File.join(root, "tmp"))
          File.write(File.join(root, "tmp", "integration-summary.json"), JSON.pretty_generate(summary))
        end
      end
    RUBY
  end

  def run_rspec(project_root, extra_args: [], env: {})
    command_env = {
      "BUNDLE_GEMFILE" => BUNDLE_GEMFILE,
      "RUBYOPT" => nil
    }.merge(env)
    command = ["bundle", "exec", "rspec", *extra_args]

    Timeout.timeout(45) do
      if defined?(Bundler)
        Bundler.with_unbundled_env { Open3.capture3(command_env, *command, chdir: project_root) }
      else
        Open3.capture3(command_env, *command, chdir: project_root)
      end
    end
  end

  def last_store_entry(project_root)
    lines = File.readlines(File.join(project_root, "tmp", "flake-store", "failures.jsonl"), chomp: true)
    JSON.parse(lines.reject(&:empty?).last)
  end

  def debug_output(stdout, stderr)
    "stdout:\n#{stdout}\nstderr:\n#{stderr}"
  end

  it "runs a real project with published rspec-covers and rspec-hermetic enabled together" do
    Dir.mktmpdir("rspec-flake-classifier-e2e") do |project|
      write_e2e_project(project)

      stdout, stderr, status = run_rspec(project)

      expect(status.exitstatus).to eq(1), debug_output(stdout, stderr)
      expect(File).to exist(File.join(project, "tmp", "rspec-covers.json"))
      summary = JSON.parse(File.read(File.join(project, "tmp", "integration-summary.json")))
      coverage_locations = summary.fetch("covers_examples").flat_map { |example| example.fetch("executed_locations") }
      hermetic_changes = summary.fetch("hermetic_records").flat_map { |record| record.fetch("changes") }
      store_entry = last_store_entry(project)

      expect(summary.fetch("rspec_covers_version")).to match(/\A0\./)
      expect(summary.fetch("rspec_hermetic_version")).to match(/\A0\./)
      expect(coverage_locations.any? { |location| location.fetch("file", "").end_with?("lib/e2e_subject.rb") }).to be(true)
      expect(hermetic_changes.any? { |change| change.fetch("key").include?("state/marker.txt") }).to be(true)
      expect(store_entry.fetch("labels")).to include("network", "suspected_flaky_deflaker", "io")
      expect(store_entry.dig("metadata", "coverage").keys.any? { |file| file.end_with?("lib/e2e_subject.rb") }).to be(true)
      expect(store_entry.dig("metadata", "probes", "files").join).to include("state/marker.txt")
    end
  end

  it "feeds a failing run into the official Buildkite RSpec collector" do
    with_buildkite_endpoint do |endpoint, requests|
      Dir.mktmpdir("rspec-flake-classifier-buildkite-e2e") do |project|
        write_e2e_project(project, buildkite: true)

        stdout, stderr, status = run_rspec(
          project,
          env: { "BUILDKITE_ANALYTICS_ENDPOINT" => endpoint }
        )

        expect(status.exitstatus).to eq(1), debug_output(stdout, stderr)
        request = drain_queue(requests).find { |item| item.fetch(:path) == "/uploads" }
        expect(request).not_to be_nil
        payload = decode_buildkite_payload(request)
        failed = payload.fetch("data").find { |item| item.fetch("result") == "failed" }

        expect(request.fetch(:authorization)).to eq('Token token="e2e-token"')
        expect(payload.fetch("tags")).to include("component" => "rspec-flake-classifier")
        expect(failed.fetch("failure_reason")).to include("Net::HTTP timed out")
        expect(failed.fetch("tags")).to include(
          "fixture.example_tagged" => "true",
          "rspec_flake_classifier.flaky" => "true"
        )
        expect(failed.dig("tags", "rspec_flake_classifier.labels")).to include("network")
      end
    end
  end

  it "emits CircleCI store_test_results input and validates the CircleCI config" do
    skip "circleci CLI is not installed" unless executable?("circleci")

    Dir.mktmpdir("rspec-flake-classifier-circleci-e2e") do |project|
      write_e2e_project(project)
      write_circleci_config(project)

      stdout, stderr, status = run_rspec(
        project,
        extra_args: [
          "--format", "progress",
          "--format", "RSpec::FlakeClassifier::JUnitFormatter",
          "--out", "test-results/rspec/rspec.xml"
        ]
      )
      junit_path = File.join(project, "test-results", "rspec", "rspec.xml")
      xml = File.read(junit_path)
      validate_stdout, validate_stderr, validate_status = Open3.capture3(
        "circleci",
        "--skip-update-check",
        "config",
        "validate",
        ".circleci/config.yml",
        chdir: project
      )

      expect(status.exitstatus).to eq(1), debug_output(stdout, stderr)
      expect(xml).to include("<testsuite")
      expect(xml).to include('flaky="true"')
      expect(xml).to include("circleci.flaky")
      expect(xml).to include("circleci.flaky_labels")
      expect(validate_status).to be_success, debug_output(validate_stdout, validate_stderr)
    end
  end

  def with_buildkite_endpoint
    requests = Queue.new
    port = free_tcp_port
    server = WEBrick::HTTPServer.new(
      BindAddress: "127.0.0.1",
      Port: port,
      Logger: WEBrick::Log.new(File::NULL, WEBrick::Log::FATAL),
      AccessLog: []
    )
    server.mount_proc("/uploads") do |request, response|
      requests << {
        path: request.path,
        authorization: request["authorization"],
        encoding: request["content-encoding"],
        body: request.body
      }
      response.status = 200
      response.body = "{}"
    end
    thread = Thread.new { server.start }
    wait_for_port(port)

    yield "http://127.0.0.1:#{port}/uploads", requests
  ensure
    server&.shutdown
    thread&.join(2)
  end

  def free_tcp_port
    socket = TCPServer.new("127.0.0.1", 0)
    socket.addr[1]
  ensure
    socket&.close
  end

  def wait_for_port(port)
    Timeout.timeout(5) do
      loop do
        socket = TCPSocket.new("127.0.0.1", port)
        socket.close
        break
      rescue Errno::ECONNREFUSED
        sleep 0.01
      end
    end
  end

  def drain_queue(queue)
    values = []
    loop { values << queue.pop(true) }
  rescue ThreadError
    values
  end

  def decode_buildkite_payload(request)
    expect(request.fetch(:encoding)).to eq("gzip")
    body = Zlib::GzipReader.new(StringIO.new(request.fetch(:body))).read
    JSON.parse(body)
  end

  def executable?(command)
    ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? do |path|
      File.executable?(File.join(path, command))
    end
  end

  def write_circleci_config(root)
    write_file(root, ".circleci/config.yml", <<~'YAML')
      version: 2.1

      jobs:
        test:
          docker:
            - image: cimg/ruby:3.3
          steps:
            - checkout
            - run:
                name: Install dependencies
                command: bundle install
            - run:
                name: Run RSpec with flake classifier JUnit output
                command: bundle exec rspec --format progress --format RSpec::FlakeClassifier::JUnitFormatter --out test-results/rspec/rspec.xml
            - store_test_results:
                path: test-results

      workflows:
        test:
          jobs:
            - test
    YAML
  end
end
