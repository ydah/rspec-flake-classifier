# frozen_string_literal: true

require_relative "integrations"

module RSpec
  module FlakeClassifier
    class ProbeEvidence
      EMPTY = {
        resources: [],
        files: [],
        sockets: [],
        source: nil
      }.freeze

      def initialize(provider: nil)
        @provider = provider
      end

      def collect(example)
        data = from_integration(example).merge(from_provider(example)) do |_key, integration_value, provider_value|
          merge_value(integration_value, provider_value)
        end.merge(from_metadata(example)) do |_key, provider_value, metadata_value|
          merge_value(provider_value, metadata_value)
        end
        EMPTY.merge(data)
      end

      private

      attr_reader :provider

      def from_integration(example)
        normalize(Integrations.probe_for(example))
      end

      def from_provider(example)
        return {} unless provider

        normalize(provider.call(example))
      rescue StandardError => e
        { resources: ["probe provider failed: #{e.class}: #{e.message}"] }
      end

      def from_metadata(example)
        metadata = example.metadata
        normalize(
          resources: metadata[:flake_classifier_resources] || metadata[:hermetic_resources],
          files: metadata[:flake_classifier_files] || metadata[:hermetic_files],
          sockets: metadata[:flake_classifier_sockets] || metadata[:hermetic_sockets],
          source: metadata[:flake_classifier_source]
        )
      end

      def normalize(data)
        hash = data || {}
        {
          resources: array_value(hash, :resources),
          files: array_value(hash, :files),
          sockets: array_value(hash, :sockets),
          source: hash[:source] || hash["source"]
        }.compact
      end

      def array_value(hash, key)
        Array(hash[key] || hash[key.to_s]).compact
      end

      def merge_value(left, right)
        return right if left.nil?
        return left if right.nil?
        return [*Array(left), *Array(right)].uniq unless left.is_a?(String) || right.is_a?(String)

        [left, right].compact.join("\n")
      end
    end
  end
end
