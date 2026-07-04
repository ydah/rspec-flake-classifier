# frozen_string_literal: true

require "stringio"
require "tmpdir"
require "rspec/flake/classifier/cli"
require "rspec/flake/classifier/formatter"
require "rspec/covers"
require "rspec/hermetic"

RSpec.describe RSpec::FlakeClassifier do
  class FakeRunner
    def initialize(statuses)
      @statuses = statuses.dup
    end

    def run(example_ids, seed: nil, env: {}, extra_args: [])
      status = @statuses.shift || "passed"
      RSpec::FlakeClassifier::Rerun::Result.new(
        example_ids: Array(example_ids),
        seed: seed,
        status: status,
        exit_status: status == "passed" ? 0 : 1,
        stdout: "",
        stderr: "",
        duration: 1.0,
        command: ["fake", *Array(extra_args)]
      )
    end
  end

  FakeExample = Struct.new(:id, :metadata, :exception, keyword_init: true)

  it "has a version number and keeps the generated constant path compatible" do
    expect(described_class::VERSION).not_to be_nil
    expect(Rspec::Flake::Classifier).to eq(described_class)
  end

  it "normalizes unstable failure details before hashing" do
    first = described_class::Signature.new(
      message: "expected #<User:0x00007fa> at /tmp/a/spec.rb:12 with seed 123",
      backtrace: ["/tmp/a/spec.rb:12:in `block'"]
    )
    second = described_class::Signature.new(
      message: "expected #<User:0x00008ff> at /tmp/b/spec.rb:99 with seed 456",
      backtrace: ["/tmp/b/spec.rb:99:in `block'"]
    )

    expect(first.digest).to eq(second.digest)
  end

  it "stores signature history as aggregated JSONL records" do
    Dir.mktmpdir do |dir|
      store = described_class::Store::JSONLStore.new(dir)
      signature = described_class::Signature.new(message: "Net::HTTP timeout", backtrace: [])
      classification = described_class.classify(message: "Net::HTTP timeout")

      store.record(signature, classification: classification, metadata: { example_id: "spec/a_spec.rb[1:1]" })
      store.record(signature, classification: classification, metadata: { example_id: "spec/a_spec.rb[1:1]" })

      entry = store.find(signature.digest)
      expect(entry["occurrences"]).to eq(2)
      expect(entry["labels"]).to include("network")
      expect(store.known_flake?(signature.digest)).to be(true)
    end
  end

  it "classifies common Luo taxonomy signals" do
    result = described_class.classify(
      message: 'expected [1, 2, 3] got [3, 2, 1] and 1.0000001 was expected to equal 1.0',
      backtrace: ["spec/user_spec.rb:10:in `sleep'"],
      duration_samples: [0.1, 0.5]
    )

    expect(result.labels.map(&:category)).to include(
      "unordered_collections",
      "floating_point",
      "async_wait"
    )
  end

  it "marks covered-but-unchanged failures as deflaker suspects" do
    result = described_class::Deflaker.new.suspect?(
      coverage: { "app/user.rb" => [10, 11] },
      changed_lines: { "app/order.rb" => [20] }
    )

    expect(result).to be_suspected
  end

  it "records deflaker and probe evidence from the RSpec integration" do
    Dir.mktmpdir do |dir|
      config = described_class::Configuration.new
      config.store = dir
      config.deflaker = true
      config.changed_lines_provider = -> { { "app/order.rb" => [20] } }
      config.probe_provider = lambda do |_example|
        {
          resources: ["fd leak"],
          files: ["tmp/cache"],
          sockets: ["api.example.test:443"]
        }
      end
      example = FakeExample.new(
        id: "spec/a_spec.rb[1:2]",
        metadata: { file_path: "spec/a_spec.rb", line_number: 2 },
        exception: RuntimeError.new("expected true")
      )

      described_class::RSpecIntegration.handle_failure(
        example,
        config,
        prior_examples: ["spec/a_spec.rb[1:1]"],
        coverage: { "app/user.rb" => [10, 11] }
      )

      entry = described_class::Store::JSONLStore.new(dir).entries.first
      expect(entry["labels"]).to include(
        "suspected_flaky_deflaker",
        "network",
        "io",
        "resource_leak"
      )
      expect(entry.dig("metadata", "prior_examples")).to eq(["spec/a_spec.rb[1:1]"])
      expect(example.metadata.dig(:flake_classifier, :deflaker, "suspected")).to be(true)
    end
  end

  it "auto-detects rspec-covers compatible coverage adapters" do
    covers = Module.new do
      def self.coverage_for(_example)
        { "app/user.rb" => [10] }
      end
    end
    stub_const("RSpec::Covers", covers)

    expect(described_class::Integrations.coverage_for(double(:example))).to eq("app/user.rb" => [10])
  end

  it "reads executed locations from rspec-covers reporter results" do
    RSpec::Covers.reset!
    example = instance_double(RSpec::Core::Example, id: "spec/a_spec.rb[1:1]")
    result = RSpec::Covers::ExampleResult.new(
      id: "spec/a_spec.rb[1:1]",
      executed_locations: [
        RSpec::Covers::CodeLocation.new(file: File.join(Dir.pwd, "app/user.rb"), line: 42)
      ]
    )
    RSpec::Covers.reporter.record(result)

    expect(described_class::Integrations.coverage_for(example)).to eq("app/user.rb" => [42])
  end

  it "auto-detects rspec-hermetic compatible probe adapters" do
    hermetic = Module.new do
      def self.evidence_for(_example)
        { resources: ["fd"], files: ["tmp/a"], sockets: ["example.test:443"] }
      end
    end
    stub_const("RSpec::Hermetic", hermetic)

    expect(described_class::Integrations.probe_for(double(:example))).to include(
      resources: ["fd"],
      files: ["tmp/a"],
      sockets: ["example.test:443"]
    )
  end

  it "reads state changes from rspec-hermetic runner records" do
    example = instance_double(RSpec::Core::Example, id: "spec/a_spec.rb[1:1]")
    changes = RSpec::Hermetic::ChangeSet.new(
      changes: [
        RSpec::Hermetic::Change.new(probe: :filesystem, key: "tmp/cache", before: "missing", after: "created"),
        RSpec::Hermetic::Change.new(probe: :resources, key: "fd:12", before: "closed", after: "open")
      ],
      before_errors: {},
      after_errors: {},
      before_timings: {},
      after_timings: {}
    )
    runner = instance_double(RSpec::Hermetic::Runner, records: [{ example: example, changes: changes }])
    allow(RSpec::Hermetic).to receive(:runner).and_return(runner)

    evidence = described_class::Integrations.probe_for(example)

    expect(evidence.fetch(:files).join).to include("filesystem:tmp/cache")
    expect(evidence.fetch(:resources).join).to include("resources:fd:12")
  end

  it "tags Buildkite collector executions when the real collector is active" do
    tags = []
    collector = Module.new do
      define_singleton_method(:tag_execution) { |key, value| tags << [key, value] }
    end
    stub_const("Buildkite", Module.new)
    stub_const("Buildkite::TestCollector", collector)
    signature = described_class::Signature.new(message: "Net::HTTP timed out", backtrace: [])
    classification = described_class.classify(message: "Net::HTTP timed out")

    example = instance_double(RSpec::Core::Example, id: "spec/a_spec.rb[1:1]")

    described_class::Integrations.tag_ci_execution(example: example, signature: signature, classification: classification)

    expect(tags).to include(
      ["rspec_flake_classifier.flaky", "true"],
      ["rspec_flake_classifier.labels", "network"],
      ["rspec_flake_classifier.signature", signature.digest]
    )
  end

  it "distinguishes true failures from flaky reruns" do
    protocol = described_class::Rerun::Protocol.new(
      runner: FakeRunner.new(%w[failed failed failed]),
      same_order_runs: 3
    )

    expect(protocol.investigate("spec/a_spec.rb[1:1]")).to be_true_failure
  end

  it "treats isolated nondeterminism without prior examples as non-order-dependent" do
    protocol = described_class::Rerun::Protocol.new(
      runner: FakeRunner.new(%w[failed passed passed]),
      same_order_runs: 2
    )

    result = protocol.investigate("spec/a_spec.rb[1:1]")

    expect(result).to be_flaky
    expect(result.order_type).to eq("nod")
  end

  it "classifies order-dependent flakes when sequence reruns fail but isolated reruns pass" do
    protocol = described_class::Rerun::Protocol.new(
      runner: FakeRunner.new(%w[failed passed passed passed]),
      same_order_runs: 2
    )

    result = protocol.investigate(
      "spec/a_spec.rb[1:2]",
      prior_examples: ["spec/a_spec.rb[1:1]"]
    )

    expect(result).to be_flaky
    expect(result.order_type).to eq("od")
    expect(result.dependency_examples).to eq(["spec/a_spec.rb[1:1]"])
    expect(result.dependency_role).to eq("victim")
  end

  it "renders CLI classification output as JSON" do
    stdout = StringIO.new
    status = described_class::CLI.new(
      ["classify", "Net::HTTP", "timed", "out", "--json"],
      stdout: stdout,
      stderr: StringIO.new
    ).run

    expect(status).to eq(0)
    expect(stdout.string).to include("network")
  end

  it "persists classify-from-store results back into the JSONL store" do
    Dir.mktmpdir do |dir|
      store = described_class::Store::JSONLStore.new(dir)
      signature = described_class::Signature.new(message: "Net::HTTP timed out", backtrace: [])
      store.record(signature)
      stdout = StringIO.new

      status = described_class::CLI.new(
        ["classify", "--from-store", "--store", dir, "--json"],
        stdout: stdout,
        stderr: StringIO.new
      ).run

      entry = store.find(signature.digest)
      expect(status).to eq(0)
      expect(entry["labels"]).to include("network")
      expect(entry.dig("metadata", "classified_by")).to eq("rspec-flake classify")
    end
  end

  it "exports FlakeFlagger-style static features" do
    features = described_class::Features.new.extract(
      source: "it('waits') { sleep 1; expect(Net::HTTP).to be_truthy }",
      duration: 1.2,
      metadata: { example_id: "spec/a_spec.rb[1:1]" }
    )

    expect(features["uses_network"]).to be(true)
    expect(features["uses_async_wait"]).to be(true)
    expect(features["duration"]).to eq(1.2)
    expect(features["metadata"]).to include("example_id" => "spec/a_spec.rb[1:1]")
  end

  it "prioritizes reruns from exported features" do
    predictions = described_class::Predictor.new.rank(
      [
        { "file" => "stable_spec.rb", "uses_network" => false },
        { "file" => "flaky_spec.rb", "uses_network" => true, "uses_async_wait" => true, "duration" => 8.0 }
      ]
    )

    expect(predictions.first["file"]).to eq("flaky_spec.rb")
    expect(predictions.first["priority"]).to eq("high")
  end

  it "trains predictor weights from labeled feature records" do
    model = described_class::Predictor.train(
      [
        { "uses_network" => true, "uses_async_wait" => true, "flaky" => true },
        { "uses_network" => false, "uses_async_wait" => false, "flaky" => false }
      ]
    )

    expect(model.weights.fetch("uses_network")).to be > 0.0
    expect(model.score("uses_network" => true)).to be > model.score("uses_network" => false)
  end

  it "evaluates classification, deflaker, signature, and OD/NOD metrics" do
    evaluator = described_class::Evaluation.new
    predictions = [
      { "id" => "a", "labels" => ["network", "time"] },
      { "id" => "b", "labels" => ["randomness", "time"] }
    ]
    ground_truth = [
      { "id" => "a", "labels" => ["network"] },
      { "id" => "b", "labels" => ["time"] }
    ]
    records = [
      { "id" => "a", "status" => "flaky", "digest" => "1", "labels" => ["suspected_flaky_deflaker"], "order_type" => "od" },
      { "id" => "b", "status" => "flaky", "digest" => "2", "labels" => ["network"], "order_type" => "nod" }
    ]

    expect(evaluator.classification(predictions: predictions, ground_truth: ground_truth)).to include(
      "top1_accuracy" => 0.5,
      "top2_accuracy" => 1.0
    )
    expect(evaluator.deflaker(records: records)).to include("recall" => 0.5)
    expect(evaluator.signatures(records: records)).to include("capture_rate" => 1.0)
    expect(evaluator.idflakies(records: records)).to include("od_ratio" => 0.5, "nod_ratio" => 0.5)
  end

  it "runs train and evaluate from the CLI" do
    Dir.mktmpdir do |dir|
      features_path = File.join(dir, "features.jsonl")
      model_path = File.join(dir, "weights.json")
      predictions_path = File.join(dir, "predictions.json")
      truth_path = File.join(dir, "truth.json")
      File.write(features_path, <<~JSONL)
        {"file":"a_spec.rb","uses_network":true,"flaky":true}
        {"file":"b_spec.rb","uses_network":false,"flaky":false}
      JSONL
      File.write(predictions_path, JSON.generate([{ "id" => "a", "labels" => ["network"] }]))
      File.write(truth_path, JSON.generate([{ "id" => "a", "labels" => ["network"] }]))

      train_status = described_class::CLI.new(
        ["train", features_path, "--out", model_path, "--json"],
        stdout: StringIO.new,
        stderr: StringIO.new
      ).run
      output = StringIO.new
      evaluate_status = described_class::CLI.new(
        ["evaluate", "--predictions", predictions_path, "--ground-truth", truth_path, "--json"],
        stdout: output,
        stderr: StringIO.new
      ).run

      expect(train_status).to eq(0)
      expect(File).to exist(model_path)
      expect(evaluate_status).to eq(0)
      expect(output.string).to include("top1_accuracy")
    end
  end

  it "reports sensitive factors when rerun outcomes change" do
    result = described_class::Sensitivity.new(
      runner: FakeRunner.new(%w[passed failed])
    ).analyze("spec/a_spec.rb[1:1]", factors: [:network])

    expect(result.factors.dig("network", "sensitive")).to be(true)
  end

  it "emits flaky metadata from the JSON formatter" do
    example = instance_double(
      RSpec::Core::Example,
      id: "spec/a_spec.rb[1:1]",
      full_description: "net request times out",
      metadata: { file_path: "spec/a_spec.rb", line_number: 1 },
      exception: RuntimeError.new("Net::HTTP timed out")
    )
    notification = instance_double(RSpec::Core::Notifications::ExampleNotification, example: example)
    output = StringIO.new
    formatter = described_class::Formatter.new(output)

    formatter.example_failed(notification)
    formatter.dump_summary(nil)

    expect(output.string).to include('"flaky": true')
    expect(output.string).to include('"network"')
    expect(output.string).to include('"buildkite"')
    expect(output.string).to include('"circleci"')
  end

  it "emits CI metadata in the JUnit formatter" do
    example = instance_double(
      RSpec::Core::Example,
      id: "spec/a_spec.rb[1:1]",
      full_description: "net request times out",
      metadata: { file_path: "spec/a_spec.rb", line_number: 1 },
      exception: RuntimeError.new("Net::HTTP timed out")
    )
    notification = instance_double(RSpec::Core::Notifications::ExampleNotification, example: example)
    output = StringIO.new
    formatter = described_class::JUnitFormatter.new(output)

    formatter.example_failed(notification)
    formatter.dump_summary(nil)

    expect(output.string).to include('flaky="true"')
    expect(output.string).to include("buildkite.flaky")
    expect(output.string).to include("circleci.flaky")
  end
end
