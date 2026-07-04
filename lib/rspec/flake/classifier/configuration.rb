# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    class Configuration
      DEFAULT_STORE = ".rspec_flake_store"

      attr_accessor :store, :auto_rerun, :deflaker, :rspec_command,
                    :same_order_runs, :skip_known_flakes, :coverage_provider,
                    :changed_lines_provider, :probe_provider, :run_sensitivity,
                    :sensitivity_factors

      def initialize
        @store = DEFAULT_STORE
        @auto_rerun = false
        @deflaker = false
        @rspec_command = nil
        @same_order_runs = 3
        @skip_known_flakes = false
        @coverage_provider = nil
        @changed_lines_provider = nil
        @probe_provider = nil
        @run_sensitivity = false
        @sensitivity_factors = %i[time randomness network]
      end

      def auto_rerun_attempts
        return same_order_runs unless auto_rerun.is_a?(Hash)

        Integer(auto_rerun.fetch(:failures, same_order_runs))
      rescue ArgumentError, TypeError
        same_order_runs
      end

      def store_path
        store.to_s.empty? ? DEFAULT_STORE : store.to_s
      end
    end
  end
end
