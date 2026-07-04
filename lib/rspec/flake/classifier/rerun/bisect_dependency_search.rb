# frozen_string_literal: true

require_relative "result"

module RSpec
  module FlakeClassifier
    module Rerun
      class BisectDependencySearch
        BisectRunResult = Struct.new(:all_example_ids, :failed_example_ids, keyword_init: true)

        def initialize(runner:)
          @runner = runner
        end

        def find(example_id, prior_examples, seed: nil)
          return [] if prior_examples.empty?

          require_rspec_bisect!
          result = minimizer(example_id, prior_examples, seed).find_minimal_repro
          Array(result) - [example_id]
        rescue LoadError, NameError, StandardError
          nil
        end

        private

        attr_reader :runner

        def require_rspec_bisect!
          require "rspec/core/bisect/example_minimizer"
        end

        def minimizer(example_id, prior_examples, seed)
          RSpec::Core::Bisect::ExampleMinimizer.new(
            ShellCommand.new,
            RunnerAdapter.new(runner, example_id, prior_examples, seed),
            NullNotifier.new
          )
        end

        class ShellCommand
          def original_cli_args
            []
          end

          def repro_command_from(locations)
            locations.join(" ")
          end
        end

        class RunnerAdapter
          def initialize(runner, example_id, prior_examples, seed)
            @runner = runner
            @example_id = example_id
            @prior_examples = prior_examples
            @seed = seed
          end

          def original_results
            BisectRunResult.new(
              all_example_ids: @prior_examples + [@example_id],
              failed_example_ids: [@example_id]
            )
          end

          def run(example_ids)
            result = @runner.run(example_ids, seed: @seed)
            BisectRunResult.new(
              all_example_ids: Array(example_ids),
              failed_example_ids: result.failed? ? [@example_id] : []
            )
          end
        end

        class NullNotifier
          def publish(*); end
        end
      end
    end
  end
end
