# frozen_string_literal: true

require "json"

module RSpec
  module FlakeClassifier
    class Predictor
      WEIGHTS = {
        "duration" => 0.15,
        "uses_network" => 0.2,
        "uses_filesystem" => 0.08,
        "uses_time" => 0.15,
        "uses_randomness" => 0.15,
        "uses_concurrency" => 0.17,
        "uses_async_wait" => 0.2
      }.freeze

      attr_reader :weights

      def self.train(examples)
        new(weights: Trainer.new(Array(examples)).weights)
      end

      def self.load(path)
        payload = JSON.parse(File.read(path))
        new(weights: payload.fetch("weights", payload))
      end

      def initialize(weights: WEIGHTS)
        @weights = normalize_weights(weights)
      end

      def score(features)
        score = weights.sum do |key, weight|
          feature_score(features, key) * weight
        end
        [[score, 0.0].max, 1.0].min.round(4)
      end

      def rank(feature_sets)
        Array(feature_sets).map do |features|
          features.merge("flake_score" => score(features), "priority" => priority(score(features)))
        end.sort_by { |features| -features.fetch("flake_score") }
      end

      def to_h
        { "weights" => weights }
      end

      private

      def feature_score(features, key)
        value = features[key] || features[key.to_sym]
        return duration_score(value) if key == "duration"

        value ? 1.0 : 0.0
      end

      def duration_score(value)
        duration = Float(value || 0.0)
        return 0.0 unless duration.positive?

        [duration / 10.0, 1.0].min
      rescue ArgumentError, TypeError
        0.0
      end

      def priority(score)
        return "high" if score >= 0.45
        return "medium" if score >= 0.2

        "low"
      end

      def normalize_weights(input)
        weights = WEIGHTS.merge(stringify_keys(input)).transform_values { |value| Float(value) }
        total = weights.values.sum
        return WEIGHTS if total <= 0.0

        weights.transform_values { |value| (value / total).round(6) }
      rescue ArgumentError, TypeError
        WEIGHTS
      end

      def stringify_keys(hash)
        hash.each_with_object({}) { |(key, value), result| result[key.to_s] = value }
      end

      class Trainer
        def initialize(examples)
          @examples = examples
        end

        def weights
          positives = examples.select { |example| flaky?(example) }
          negatives = examples.reject { |example| flaky?(example) }
          return WEIGHTS if positives.empty? || negatives.empty?

          raw = WEIGHTS.keys.to_h do |key|
            [key, [average(positives, key) - average(negatives, key), 0.0].max]
          end
          normalize(raw)
        end

        private

        attr_reader :examples

        def flaky?(example)
          value = example["flaky"] || example[:flaky] || example["label"] || example[:label] ||
                  example["status"] || example[:status]
          value == true || value.to_s == "flaky"
        end

        def average(records, key)
          records.sum { |record| feature_score(record, key) } / records.length.to_f
        end

        def feature_score(record, key)
          value = record[key] || record[key.to_sym]
          return duration_score(value) if key == "duration"

          value ? 1.0 : 0.0
        end

        def duration_score(value)
          duration = Float(value || 0.0)
          return 0.0 unless duration.positive?

          [duration / 10.0, 1.0].min
        rescue ArgumentError, TypeError
          0.0
        end

        def normalize(raw)
          total = raw.values.sum
          return WEIGHTS if total <= 0.0

          raw.transform_values { |value| (value / total).round(6) }
        end
      end
    end
  end
end
