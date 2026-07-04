# frozen_string_literal: true

require "coverage"

module RSpec
  module FlakeClassifier
    class CoverageSnapshot
      def self.capture
        return null unless Coverage.respond_to?(:running?) && Coverage.running?
        return null unless Coverage.respond_to?(:peek_result)

        new(Coverage.peek_result)
      rescue RuntimeError
        null
      end

      def self.null
        new({})
      end

      def initialize(data)
        @data = normalize(data)
      end

      def delta
        after = self.class.capture_snapshot
        after.each_with_object({}) do |(file, counts), result|
          changed = line_delta(Array(@data[file]), counts)
          result[relative_path(file)] = changed unless changed.empty?
        end
      end

      def self.capture_snapshot
        return {} unless Coverage.respond_to?(:running?) && Coverage.running?
        return {} unless Coverage.respond_to?(:peek_result)

        normalize_static(Coverage.peek_result)
      rescue RuntimeError
        {}
      end

      def self.normalize_static(data)
        data.each_with_object({}) do |(file, value), result|
          result[file.to_s] = line_counts(value)
        end
      end

      def self.line_counts(value)
        return Array(value) if value.is_a?(Array)
        return Array(value[:lines]) if value.is_a?(Hash) && value.key?(:lines)
        return Array(value["lines"]) if value.is_a?(Hash) && value.key?("lines")

        []
      end

      private

      def normalize(data)
        self.class.normalize_static(data)
      end

      def line_delta(before, after)
        after.each_with_index.each_with_object([]) do |(after_count, index), lines|
          next unless count_positive?(after_count)

          before_count = before[index]
          lines << index + 1 if count_value(after_count) > count_value(before_count)
        end
      end

      def count_positive?(count)
        count_value(count).positive?
      end

      def count_value(count)
        Integer(count || 0)
      rescue ArgumentError, TypeError
        0
      end

      def relative_path(file)
        path = file.to_s
        return path unless path.start_with?(Dir.pwd)

        path.delete_prefix("#{Dir.pwd}/")
      end
    end
  end
end
