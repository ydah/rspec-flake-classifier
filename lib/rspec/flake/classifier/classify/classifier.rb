# frozen_string_literal: true

require_relative "context"
require_relative "result"

module RSpec
  module FlakeClassifier
    module Classify
      class Classifier
        RECOMMENDATIONS = {
          "test_order_dependency" => "Isolate shared state and inspect polluter or cleaner examples.",
          "async_wait" => "Replace sleeps with observable waits or Capybara matchers.",
          "concurrency" => "Synchronize shared state and make thread lifecycle explicit.",
          "resource_leak" => "Close leaked resources in example cleanup hooks.",
          "network" => "Stub external calls with WebMock/VCR and fail on real sockets.",
          "time" => "Freeze time and cover timezone or date-boundary cases explicitly.",
          "io" => "Use isolated temp paths and avoid filesystem order assumptions.",
          "randomness" => "Fix srand or dependency seeds and avoid random production data in assertions.",
          "floating_point" => "Assert with tolerance instead of exact float equality.",
          "unordered_collections" => "Use match_array/contain_exactly or compare sets.",
          "infrastructure" => "Check CI host limits, disk, memory, and scheduler pressure.",
          "suspected_flaky_deflaker" => "Review recent changes first; this failure did not cover changed lines.",
          "known_flaky" => "Inspect the stored classification and linked commits."
        }.freeze

        def classify(input = nil, **attributes)
          context = build_context(input, attributes)
          labels = detectors.each_with_object([]) do |detector, result|
            detected = detector.call(context)
            next unless detected

            detected.is_a?(Array) ? result.concat(detected.compact) : result << detected
          end
          status = labels.empty? ? "unknown" : "flaky"

          Result.new(status: status, labels: labels, evidence: labels.flat_map(&:evidence))
        end

        private

        def build_context(input, attributes)
          return input if input.is_a?(Context)

          if input.respond_to?(:message)
            attributes[:message] ||= input.message
            attributes[:backtrace] ||= input.backtrace
          end

          Context.new(**attributes)
        end

        def detectors
          [
            method(:deflaker_suspect),
            method(:order_dependency),
            method(:sensitivity),
            method(:async_wait),
            method(:concurrency),
            method(:resource_leak),
            method(:network),
            method(:time),
            method(:io),
            method(:randomness),
            method(:floating_point),
            method(:unordered_collections),
            method(:infrastructure)
          ]
        end

        def order_dependency(context)
          return unless context.order_dependent

          label("test_order_dependency", 0.95, ["rerun protocol marked this example as order-dependent"])
        end

        def deflaker_suspect(context)
          result = metadata_value(context, :deflaker)
          return unless result && boolean_value(result, "suspected")

          label("suspected_flaky_deflaker", 0.9, [result.fetch("reason", "covered code did not intersect changed lines")])
        end

        def sensitivity(context)
          result = metadata_value(context, :sensitivity)
          factors = result && (result["factors"] || result[:factors])
          return unless factors

          factors.filter_map do |factor, factor_result|
            next unless boolean_value(factor_result, "sensitive")

            category = sensitivity_category(factor)
            label(category, 0.9, ["#{factor} sensitivity run changed the pass/fail outcome"])
          end
        end

        def async_wait(context)
          evidence = []
          evidence << "wait/sleep/capybara call appears in failure context" if context.text.match?(/sleep|wait|eventually|capybara|selenium/i)
          evidence << "large runtime spread across reruns" if large_duration_spread?(context.durations)
          return if evidence.empty?

          label("async_wait", evidence.length == 2 ? 0.85 : 0.65, evidence)
        end

        def concurrency(context)
          return unless context.text.match?(/thread|fiber|mutex|deadlock|race|concurrent|monitor/i)

          label("concurrency", 0.8, ["threading or race-related signal found"])
        end

        def resource_leak(context)
          evidence = []
          evidence << "resource probe reported leaked resources" unless context.resource_list.empty?
          evidence << "failure context mentions leaked or exhausted resources" if context.text.match?(/leak|too many open files|connection pool|fd|descriptor/i)
          return if evidence.empty?

          label("resource_leak", evidence.length == 2 ? 0.9 : 0.75, evidence)
        end

        def network(context)
          evidence = []
          evidence << "socket probe recorded real network use" unless context.socket_list.empty?
          evidence << "network exception or HTTP stack appears in failure context" if context.text.match?(/webmock|vcr|net::http|socket|dns|econn|timeout|timed out|connection refused/i)
          return if evidence.empty?

          label("network", evidence.length == 2 ? 0.9 : 0.8, evidence)
        end

        def time(context)
          return unless context.text.match?(/timecop|active_support::testing::timehelpers|timezone|time zone|tz|date|time\.now|today|midnight/i)

          label("time", 0.8, ["time or timezone dependency appears in failure context"])
        end

        def io(context)
          evidence = []
          evidence << "filesystem probe recorded file activity" unless context.file_list.empty?
          evidence << "filesystem exception appears in failure context" if context.text.match?(/errno::e|no such file|permission denied|file|directory|tmpdir|tmp/i)
          return if evidence.empty?

          label("io", evidence.length == 2 ? 0.9 : 0.75, evidence)
        end

        def randomness(context)
          return unless context.text.match?(/srand|securerandom|random|faker|seed|shuffle|sample/i)

          label("randomness", 0.75, ["randomness or seed signal appears in failure context"])
        end

        def floating_point(context)
          numbers = context.text.scan(/[-+]?\d+\.\d+(?:e[-+]?\d+)?/i).map(&:to_f)
          return if numbers.length < 2

          close_pair = numbers.combination(2).any? { |left, right| close_float?(left, right) }
          return unless close_pair

          label("floating_point", 0.85, ["near-equal floating point values appear in failure diff"])
        end

        def unordered_collections(context)
          arrays = context.text.scan(/\[([^\[\]]+)\]/m).map { |(body)| tokenize_array(body) }.reject(&:empty?)
          return if arrays.length < 2

          matching_set = arrays.combination(2).any? do |left, right|
            left != right && left.sort == right.sort
          end
          return unless matching_set

          label("unordered_collections", 0.85, ["array-like values contain the same elements in different order"])
        end

        def infrastructure(context)
          return unless context.text.match?(/out of memory|no space left|ci|buildkite|circleci|runner|killed|process terminated/i)

          label("infrastructure", 0.55, ["failure context points to CI or host resource pressure"])
        end

        def label(category, confidence, evidence)
          Label.new(
            category: category,
            confidence: confidence,
            evidence: evidence,
            action: RECOMMENDATIONS.fetch(category)
          )
        end

        def large_duration_spread?(durations)
          return false if durations.length < 2

          min, max = durations.minmax
          min.positive? && (max / min) >= 2.0
        end

        def close_float?(left, right)
          delta = (left - right).abs
          return false if delta.zero?

          scale = [left.abs, right.abs, 1.0].max
          delta <= scale * 1e-6
        end

        def metadata_value(context, key)
          metadata = context.metadata || {}
          metadata[key] || metadata[key.to_s]
        end

        def boolean_value(hash, key)
          return false unless hash.respond_to?(:fetch)

          hash.fetch(key, hash.fetch(key.to_sym, false)) == true
        end

        def sensitivity_category(factor)
          case factor.to_s
          when "time" then "time"
          when "randomness" then "randomness"
          when "network" then "network"
          else "infrastructure"
          end
        end

        def tokenize_array(body)
          body.split(",").map { |value| value.strip.gsub(/\A["']|["']\z/, "") }
        end
      end
    end
  end
end
