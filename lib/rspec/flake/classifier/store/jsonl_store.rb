# frozen_string_literal: true

require "fileutils"
require "json"
require "time"

module RSpec
  module FlakeClassifier
    module Store
      class JSONLStore
        FILENAME = "failures.jsonl"

        attr_reader :path

        def initialize(path)
          @path = path.to_s
        end

        def record(signature, classification: nil, metadata: {})
          current = find(signature.digest)
          now = Time.now.utc.iso8601
          entry = build_entry(signature, current, classification, metadata, now)

          FileUtils.mkdir_p(path)
          File.open(file_path, "a") { |file| file.puts(JSON.generate(entry)) }
          entry
        end

        def update_classification(digest, classification:, metadata: {})
          current = find(digest)
          return nil unless current

          classification_hash = classification_to_hash(classification)
          labels = labels_from(classification_hash)
          labels = Array(current.fetch("labels", [])) if labels.empty?
          entry = current.merge(
            "classification" => classification_hash,
            "labels" => labels,
            "metadata" => current.fetch("metadata", {}).merge(stringify_keys(metadata))
          )
          FileUtils.mkdir_p(path)
          File.open(file_path, "a") { |file| file.puts(JSON.generate(entry)) }
          entry
        end

        def find(digest)
          all[digest]
        end

        def known_flake?(digest)
          entry = find(digest)
          return false unless entry

          labels = Array(entry["labels"]).map(&:to_s)
          entry.dig("classification", "status") == "flaky" || labels.any? { |label| label.to_s.include?("flaky") }
        end

        def all
          return {} unless File.file?(file_path)

          File.foreach(file_path).each_with_object({}) do |line, entries|
            next if line.strip.empty?

            entry = JSON.parse(line)
            entries[entry.fetch("digest")] = entry
          rescue JSON::ParserError
            next
          end
        end

        def entries
          all.values.sort_by { |entry| entry.fetch("last_seen", "") }.reverse
        end

        private

        def file_path
          File.join(path, FILENAME)
        end

        def build_entry(signature, current, classification, metadata, now)
          classification_hash = classification_to_hash(classification)
          labels = labels_from(classification_hash)
          labels = Array(current&.fetch("labels", [])) if labels.empty?

          {
            "digest" => signature.digest,
            "normalized" => signature.normalized,
            "first_seen" => current&.fetch("first_seen", nil) || now,
            "last_seen" => now,
            "occurrences" => current&.fetch("occurrences", 0).to_i + 1,
            "classification" => classification_hash,
            "labels" => labels,
            "example_ids" => merge_values(current, "example_ids", metadata[:example_id]),
            "commits" => merge_values(current, "commits", metadata[:commit]),
            "metadata" => stringify_keys(metadata)
          }
        end

        def classification_to_hash(classification)
          return nil unless classification
          return classification.to_h if classification.respond_to?(:to_h)

          classification
        end

        def labels_from(classification_hash)
          Array(classification_hash&.fetch("labels", nil)).map do |label|
            if label.respond_to?(:fetch)
              label.fetch("category", label.fetch(:category, label.to_s))
            else
              label.to_s
            end
          end
        end

        def merge_values(current, key, value)
          values = Array(current&.fetch(key, []))
          values << value if value
          values.map(&:to_s).uniq
        end

        def stringify_keys(hash)
          hash.each_with_object({}) do |(key, value), result|
            result[key.to_s] = value
          end
        end
      end
    end
  end
end
