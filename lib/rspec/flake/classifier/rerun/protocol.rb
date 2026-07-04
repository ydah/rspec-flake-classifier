# frozen_string_literal: true

require_relative "isolated_runner"
require_relative "bisect_dependency_search"

module RSpec
  module FlakeClassifier
    module Rerun
      class Protocol
        attr_reader :runner, :same_order_runs

        def initialize(runner: IsolatedRunner.new, same_order_runs: 3)
          @runner = runner
          @same_order_runs = same_order_runs
        end

        def investigate(example_id, seed: nil, prior_examples: [])
          sequence = Array(prior_examples) + [example_id]
          runs = run_same_order(sequence, seed)
          return true_failure(example_id, runs) if runs.all?(&:failed?)

          single = runner.run(example_id, seed: seed, extra_args: ["--order", "defined"])
          runs << single

          if !Array(prior_examples).empty? && runs.any?(&:failed?) && single.passed?
            dependencies = find_dependency(example_id, prior_examples, seed)
            return flaky(example_id, "od", runs, dependencies, "victim")
          end

          flaky(example_id, "nod", runs)
        end

        private

        def run_same_order(example_ids, seed)
          Array.new(same_order_runs) { runner.run(example_ids, seed: seed) }
        end

        def true_failure(example_id, runs)
          Investigation.new(example_id: example_id, status: "true_failure", order_type: nil, runs: runs)
        end

        def flaky(example_id, order_type, runs, dependency_examples = [], dependency_role = nil)
          Investigation.new(
            example_id: example_id,
            status: "flaky",
            order_type: order_type,
            runs: runs,
            dependency_examples: dependency_examples,
            dependency_role: dependency_role
          )
        end

        def find_dependency(example_id, prior_examples, seed)
          candidates = Array(prior_examples)
          return [] if candidates.empty?

          bisect_result = BisectDependencySearch.new(runner: runner).find(example_id, candidates, seed: seed)
          return bisect_result if bisect_result

          found = []
          search = candidates

          until search.empty?
            half_size = [(search.length / 2.0).ceil, 1].max
            left = search.first(half_size)
            right = search.drop(half_size)
            run = runner.run(left + [example_id], seed: seed)

            if run.failed?
              found = left
              search = left.length == search.length ? [] : left
            else
              search = right
            end
          end

          found
        end
      end
    end
  end
end
