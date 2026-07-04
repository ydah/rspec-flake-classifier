# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    class Sensitivity
      Result = Struct.new(:example_id, :factors, :runs, keyword_init: true) do
        def to_h
          {
            "example_id" => example_id,
            "factors" => factors,
            "runs" => runs.map(&:to_h)
          }
        end
      end

      def initialize(runner:)
        @runner = runner
      end

      def analyze(example_id, factors: %i[time randomness network], seed: nil)
        runs = []
        factor_results = {}

        Array(factors).each do |factor|
          case factor.to_sym
          when :time
            factor_results["time"] = run_time_variants(example_id, seed, runs)
          when :randomness
            factor_results["randomness"] = run_randomness_variants(example_id, seed, runs)
          when :network
            factor_results["network"] = run_network_variant(example_id, seed, runs)
          end
        end

        Result.new(example_id: example_id, factors: factor_results, runs: runs)
      end

      private

      attr_reader :runner

      def run_time_variants(example_id, seed, runs)
        variants = [
          ["UTC", "1704067200"],
          ["Pacific/Kiritimati", "1704067200"],
          ["America/Los_Angeles", "1704153600"]
        ]
        statuses = variants.map do |tz, timestamp|
          run = runner.run(example_id, seed: seed, env: { "TZ" => tz, "RSPEC_FLAKE_TIME_NOW" => timestamp })
          runs << run
          ["#{tz}@#{timestamp}", run.status]
        end
        factor_result(statuses)
      end

      def run_randomness_variants(example_id, seed, runs)
        seeds = [seed || 12_345, 54_321].uniq
        statuses = seeds.map do |variant_seed|
          run = runner.run(example_id, seed: variant_seed)
          runs << run
          [variant_seed.to_s, run.status]
        end
        factor_result(statuses)
      end

      def run_network_variant(example_id, seed, runs)
        allowed = runner.run(example_id, seed: seed)
        blocked = runner.run(example_id, seed: seed, env: { "RSPEC_FLAKE_BLOCK_NETWORK" => "1" })
        runs.concat([allowed, blocked])
        factor_result([["allowed", allowed.status], ["blocked", blocked.status]])
      end

      def factor_result(statuses)
        unique_statuses = statuses.map(&:last).uniq
        {
          "sensitive" => unique_statuses.length > 1,
          "observations" => statuses.to_h
        }
      end
    end
  end
end
