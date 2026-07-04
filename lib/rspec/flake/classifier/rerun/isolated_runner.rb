# frozen_string_literal: true

require "open3"
require "rbconfig"
require_relative "result"

module RSpec
  module FlakeClassifier
    module Rerun
      class IsolatedRunner
        DISABLE_ENV = "RSPEC_FLAKE_CLASSIFIER_CHILD"

        attr_reader :command

        def initialize(command: nil)
          @command = Array(command || default_command)
        end

        def run(example_ids, seed: nil, env: {}, extra_args: [])
          ids = Array(example_ids)
          args = command + ids
          args += ["--seed", seed.to_s] if seed
          args += Array(extra_args)
          child_env = { DISABLE_ENV => "1" }.merge(stringify_env(env))
          started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          stdout, stderr, process_status = Open3.capture3(child_env, *args)
          duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at

          Result.new(
            example_ids: ids,
            seed: seed,
            status: process_status.success? ? "passed" : "failed",
            exit_status: process_status.exitstatus,
            stdout: stdout,
            stderr: stderr,
            duration: duration,
            command: args
          )
        rescue SystemCallError => e
          Result.new(
            example_ids: ids,
            seed: seed,
            status: "failed",
            exit_status: nil,
            stdout: "",
            stderr: e.message,
            duration: 0.0,
            command: args
          )
        end

        private

        def default_command
          return ENV.fetch("RSPEC_FLAKE_RSPEC_COMMAND").split(" ") if ENV["RSPEC_FLAKE_RSPEC_COMMAND"]
          return ["bundle", "exec", "rspec"] if File.file?("Gemfile")

          [RbConfig.ruby, "-S", "rspec"]
        end

        def stringify_env(env)
          env.each_with_object({}) do |(key, value), result|
            result[key.to_s] = value.to_s
          end
        end
      end
    end
  end
end
