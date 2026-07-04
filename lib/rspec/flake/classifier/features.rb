# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    class Features
      RESOURCE_PATTERNS = {
        "network" => /Net::HTTP|HTTP\.|Faraday|Socket|TCPSocket|UDPSocket|WebMock|VCR/,
        "filesystem" => /\bFile\b|\bDir\b|Tempfile|Pathname|tmpdir|fixture/,
        "time" => /\bTime\b|\bDate\b|Timecop|travel_to|freeze_time|timezone|TZ/,
        "randomness" => /Random|SecureRandom|srand|shuffle|sample|Faker/,
        "concurrency" => /Thread|Fiber|Mutex|Queue|Concurrent::|fork/,
        "async_wait" => /sleep|wait|eventually|Capybara|Selenium/
      }.freeze

      def extract(file: nil, source: nil, duration: nil, metadata: {})
        source ||= file && File.file?(file) ? File.read(file) : ""
        features = {
          "file" => file,
          "duration" => duration&.to_f,
          "line_count" => source.lines.count,
          "expectation_count" => source.scan(/\b(expect|should|is_expected)\b/).length,
          "example_count" => source.scan(/\b(it|specify|example)\s+["'{(]/).length,
          "metadata" => stringify_keys(metadata)
        }

        RESOURCE_PATTERNS.each do |name, pattern|
          features["uses_#{name}"] = source.match?(pattern)
        end

        features
      end

      private

      def stringify_keys(hash)
        hash.each_with_object({}) do |(key, value), result|
          result[key.to_s] = value
        end
      end
    end
  end
end
