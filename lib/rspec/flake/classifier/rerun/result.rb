# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    module Rerun
      Result = Struct.new(
        :example_ids,
        :seed,
        :status,
        :exit_status,
        :stdout,
        :stderr,
        :duration,
        :command,
        keyword_init: true
      ) do
        def passed?
          status.to_s == "passed"
        end

        def failed?
          status.to_s == "failed"
        end

        def to_h
          {
            "example_ids" => Array(example_ids),
            "seed" => seed,
            "status" => status,
            "exit_status" => exit_status,
            "duration" => duration,
            "command" => Array(command)
          }
        end
      end

      class Investigation
        attr_reader :example_id, :status, :order_type, :runs, :dependency_examples,
                    :dependency_role

        def initialize(example_id:, status:, order_type:, runs:, dependency_examples: [], dependency_role: nil)
          @example_id = example_id
          @status = status.to_s
          @order_type = order_type&.to_s
          @runs = runs
          @dependency_examples = dependency_examples
          @dependency_role = dependency_role&.to_s
        end

        def flaky?
          status == "flaky"
        end

        def true_failure?
          status == "true_failure"
        end

        def labels
          labels = []
          labels << "flaky" if flaky?
          labels << "order-dependent" if order_type == "od"
          labels << "non-order-dependent" if order_type == "nod"
          labels << dependency_role if dependency_role
          labels
        end

        def to_h
          {
            "example_id" => example_id,
            "status" => status,
            "order_type" => order_type,
            "dependency_role" => dependency_role,
            "labels" => labels,
            "dependency_examples" => dependency_examples,
            "polluter_candidates" => dependency_role == "victim" ? dependency_examples : [],
            "runs" => runs.map(&:to_h)
          }
        end
      end
    end
  end
end
