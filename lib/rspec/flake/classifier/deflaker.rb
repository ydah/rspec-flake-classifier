# frozen_string_literal: true

require "open3"

module RSpec
  module FlakeClassifier
    class Deflaker
      Result = Struct.new(:suspected, :reason, :covered_lines, :changed_lines, keyword_init: true) do
        def suspected?
          suspected
        end

        def to_h
          {
            "suspected" => suspected,
            "reason" => reason,
            "covered_lines" => covered_lines,
            "changed_lines" => changed_lines
          }
        end
      end

      def suspect?(coverage:, changed_lines: nil, base: "HEAD")
        covered = normalize_lines(coverage)
        changed = normalize_lines(changed_lines || git_changed_lines(base))
        intersection = intersect(covered, changed)

        Result.new(
          suspected: !covered.empty? && intersection.empty?,
          reason: intersection.empty? ? "covered code did not intersect changed lines" : "covered changed lines",
          covered_lines: covered,
          changed_lines: changed
        )
      end

      def git_changed_lines(base = "HEAD")
        stdout, _stderr, status = Open3.capture3("git", "diff", "--unified=0", base)
        return {} unless status.success?

        parse_diff(stdout)
      end

      def parse_diff(diff)
        changed = Hash.new { |hash, key| hash[key] = [] }
        current_file = nil

        diff.each_line do |line|
          if (match = line.match(%r{\A\+\+\+ b/(.+)}))
            current_file = match[1]
            next
          end

          next unless current_file

          match = line.match(/\A@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@/)
          next unless match

          start = match[1].to_i
          length = (match[2] || "1").to_i
          next if length.zero?

          changed[current_file].concat((start...(start + length)).to_a)
        end

        changed.transform_values { |lines| lines.uniq.sort }
      end

      private

      def normalize_lines(lines)
        case lines
        when Hash
          lines.each_with_object({}) do |(file, file_lines), result|
            normalized = Array(file_lines).map(&:to_i).reject(&:zero?).uniq.sort
            result[file.to_s] = normalized unless normalized.empty?
          end
        when Array
          lines.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |entry, result|
            file, line = normalize_entry(entry)
            result[file] << line if file && line.positive?
          end.transform_values { |file_lines| file_lines.uniq.sort }
        else
          {}
        end
      end

      def normalize_entry(entry)
        return [entry[:file].to_s, entry[:line].to_i] if entry.is_a?(Hash) && entry.key?(:file)
        return [entry["file"].to_s, entry["line"].to_i] if entry.is_a?(Hash) && entry.key?("file")

        Array(entry).then { |file, line| [file.to_s, line.to_i] }
      end

      def intersect(left, right)
        left.each_with_object({}) do |(file, lines), result|
          common = lines & Array(right[file])
          result[file] = common unless common.empty?
        end
      end
    end
  end
end
