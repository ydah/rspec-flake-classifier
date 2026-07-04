# frozen_string_literal: true

require_relative "classifier/classify/classifier"
require_relative "classifier/configuration"
require_relative "classifier/coverage_snapshot"
require_relative "classifier/deflaker"
require_relative "classifier/example_history"
require_relative "classifier/evaluation"
require_relative "classifier/features"
require_relative "classifier/integrations"
require_relative "classifier/predictor"
require_relative "classifier/probe_evidence"
require_relative "classifier/rerun/isolated_runner"
require_relative "classifier/rerun/protocol"
require_relative "classifier/runtime_controls"
require_relative "classifier/sensitivity"
require_relative "classifier/signature"
require_relative "classifier/store/jsonl_store"
require_relative "classifier/version"

module RSpec
  module FlakeClassifier
    class Error < StandardError; end

    RuntimeControls.activate!

    class << self
      def configuration
        @configuration ||= Configuration.new
      end

      def configure(rspec_config = nil)
        yield(configuration) if block_given?
        RSpecIntegration.install(rspec_config, configuration) if rspec_config
        configuration
      end

      def signature_for(exception)
        Signature.from_exception(exception)
      end

      def store
        Store::JSONLStore.new(configuration.store_path)
      end

      def classify(input = nil, **attributes)
        Classify::Classifier.new.classify(input, **attributes)
      end

      def investigate(example_id, seed: nil, prior_examples: [], runner: nil)
        runner ||= Rerun::IsolatedRunner.new(command: configuration.rspec_command)
        Rerun::Protocol.new(
          runner: runner,
          same_order_runs: configuration.auto_rerun_attempts
        ).investigate(example_id, seed: seed, prior_examples: prior_examples)
      end

      def sensitivity(example_id, factors: configuration.sensitivity_factors, seed: nil, runner: nil)
        runner ||= Rerun::IsolatedRunner.new(command: configuration.rspec_command)
        Sensitivity.new(runner: runner).analyze(example_id, factors: factors, seed: seed)
      end
    end

    module RSpecIntegration
      module_function

      def install(rspec_config, configuration)
        return if ENV[Rerun::IsolatedRunner::DISABLE_ENV] == "1"
        return if rspec_config.instance_variable_defined?(:@flake_classifier_installed)

        rspec_config.instance_variable_set(:@flake_classifier_installed, true)
        reset!
        install_around_hook(rspec_config) do |example|
          prior_examples = RSpecIntegration.prior_examples
          coverage_before = CoverageSnapshot.capture
          example.run
          coverage = RSpecIntegration.coverage_for(example, configuration, coverage_before)
          if example.exception
            RSpecIntegration.handle_failure(
              example,
              configuration,
              prior_examples: prior_examples,
              coverage: coverage
            )
          end
        ensure
          RSpecIntegration.record_example(example)
        end
      end

      def install_around_hook(rspec_config, &hook)
        if rspec_config.respond_to?(:hooks) && rspec_config.hooks.respond_to?(:register)
          rspec_config.hooks.register(:append, :around, :each, &hook)
        else
          rspec_config.around(:each, &hook)
        end
      end

      def handle_failure(example, configuration, prior_examples: [], coverage: {})
        signature = Signature.from_exception(example.exception)
        store = Store::JSONLStore.new(configuration.store_path)
        known_flake = store.known_flake?(signature.digest)
        probes = ProbeEvidence.new(provider: configuration.probe_provider).collect(example)
        deflaker = deflaker_result(configuration, coverage)
        sensitivity = nil
        metadata = failure_metadata(example, prior_examples, coverage, probes, deflaker, sensitivity)

        if known_flake && configuration.skip_known_flakes
          store.record(signature, classification: known_classification, metadata: metadata)
          clear_exception(example)
          return
        end

        sensitivity = sensitivity_result(example, configuration)
        metadata = failure_metadata(example, prior_examples, coverage, probes, deflaker, sensitivity)

        investigation = nil
        if configuration.auto_rerun
          investigation = rerun_example(example, configuration, prior_examples)
          clear_exception(example) if investigation.flaky?
        end

        classification = classify_failure(
          example,
          investigation,
          probes: probes,
          deflaker: deflaker,
          sensitivity: sensitivity
        )
        Integrations.tag_ci_execution(example: example, signature: signature, classification: classification)
        store.record(signature, classification: classification, metadata: metadata)
        example.metadata[:flake_classifier] = {
          signature: signature.digest,
          known_flake: known_flake,
          coverage: coverage,
          deflaker: deflaker&.to_h,
          sensitivity: sensitivity&.to_h,
          probes: probes,
          investigation: investigation&.to_h,
          classification: classification.to_h
        }
      end

      def rerun_example(example, configuration, prior_examples)
        RSpec::FlakeClassifier.investigate(
          example.id,
          seed: current_seed,
          prior_examples: prior_examples,
          runner: Rerun::IsolatedRunner.new(command: configuration.rspec_command)
        )
      end

      def classify_failure(example, investigation, probes:, deflaker:, sensitivity:)
        Classify::Classifier.new.classify(
          message: example.exception.message,
          backtrace: example.exception.backtrace,
          order_dependent: investigation&.order_type == "od",
          duration_samples: investigation&.runs&.map(&:duration),
          resources: probes.fetch(:resources, []),
          files: probes.fetch(:files, []),
          sockets: probes.fetch(:sockets, []),
          source: probes[:source],
          metadata: {
            deflaker: deflaker&.to_h,
            sensitivity: sensitivity&.to_h
          }.compact
        )
      end

      def coverage_for(example, configuration, coverage_before)
        provided = provider_value(configuration.coverage_provider, example)
        return provided if provided

        integration_coverage = Integrations.coverage_for(example)
        return integration_coverage if integration_coverage

        metadata_coverage = example.metadata[:flake_classifier_coverage] || example.metadata[:covered_lines]
        return metadata_coverage if metadata_coverage

        coverage_before.delta
      end

      def deflaker_result(configuration, coverage)
        return nil unless configuration.deflaker
        return nil if coverage.nil? || coverage.empty?

        Deflaker.new.suspect?(
          coverage: coverage,
          changed_lines: changed_lines(configuration),
          base: deflaker_base(configuration)
        )
      end

      def sensitivity_result(example, configuration)
        return nil unless configuration.run_sensitivity

        RSpec::FlakeClassifier.sensitivity(
          example.id,
          factors: configuration.sensitivity_factors,
          seed: current_seed,
          runner: Rerun::IsolatedRunner.new(command: configuration.rspec_command)
        )
      end

      def changed_lines(configuration)
        provider_value(configuration.changed_lines_provider)
      end

      def deflaker_base(configuration)
        return "HEAD" unless configuration.deflaker.is_a?(Hash)

        configuration.deflaker.fetch(:base, configuration.deflaker.fetch("base", "HEAD"))
      end

      def provider_value(provider, *args)
        return nil unless provider

        return provider.call if provider.respond_to?(:arity) && provider.arity.zero?

        provider.call(*args)
      rescue StandardError
        nil
      end

      def failure_metadata(example, prior_examples, coverage, probes, deflaker, sensitivity)
        {
          example_id: example.id,
          file_path: example.metadata[:file_path],
          line_number: example.metadata[:line_number],
          prior_examples: prior_examples,
          coverage: coverage,
          probes: probes,
          deflaker: deflaker&.to_h,
          sensitivity: sensitivity&.to_h
        }.compact
      end

      def known_classification
        Classify::Result.new(
          status: "flaky",
          labels: [
            Classify::Label.new(
              category: "known_flaky",
              confidence: 1.0,
              evidence: ["signature matched the flake store"],
              action: "Inspect the stored classification and linked commits."
            )
          ]
        )
      end

      def clear_exception(example)
        example.instance_variable_set(:@exception, nil)
      end

      def prior_examples
        history.prior_examples
      end

      def record_example(example)
        history.record(example)
      end

      def reset!
        @history = ExampleHistory.new
      end

      def history
        @history ||= ExampleHistory.new
      end

      def current_seed
        return unless defined?(::RSpec) && ::RSpec.respond_to?(:configuration)

        ::RSpec.configuration.seed
      end
    end
  end
end

module Rspec
  module Flake
    Classifier = ::RSpec::FlakeClassifier unless const_defined?(:Classifier, false)
  end
end
