# frozen_string_literal: true

require "digest"

module RSpec
  module FlakeClassifier
    class Signature
      PLACEHOLDERS = {
        object_address: "0xADDR",
        tmp_path: "<TMP>",
        line: ":LINE",
        seed: "SEED",
        timestamp: "<TIME>",
        cwd: "<PWD>"
      }.freeze

      attr_reader :message, :backtrace, :normalized, :digest

      def self.from_exception(exception)
        new(
          message: exception.message,
          backtrace: Array(exception.backtrace)
        )
      end

      def initialize(message:, backtrace: [])
        @message = message.to_s
        @backtrace = Array(backtrace).map(&:to_s)
        @normalized = normalize([@message, *@backtrace].join("\n"))
        @digest = Digest::SHA256.hexdigest(@normalized)
      end

      def to_h
        {
          "digest" => digest,
          "message" => message,
          "normalized" => normalized,
          "backtrace" => backtrace
        }
      end

      private

      def normalize(text)
        normalized = text.dup
        normalized = normalized.gsub(Dir.pwd, PLACEHOLDERS.fetch(:cwd)) if Dir.pwd && !Dir.pwd.empty?
        normalized = normalized.gsub(%r{#<([^>]+):0x[0-9a-f]+>}i, '#<\1:0xADDR>')
        normalized = normalized.gsub(/0x[0-9a-f]+/i, PLACEHOLDERS.fetch(:object_address))
        normalized = normalized.gsub(%r{(?:/private)?/var/folders/[^\s:]+}, PLACEHOLDERS.fetch(:tmp_path))
        normalized = normalized.gsub(%r{(?:/private)?/tmp/[^\s:]+}, PLACEHOLDERS.fetch(:tmp_path))
        normalized = normalized.gsub(%r{:[0-9]+(?::in `[^`]+')?}, PLACEHOLDERS.fetch(:line))
        normalized = normalized.gsub(/\bseed(?:ed)?(?:\s+with)?\s+[0-9]+\b/i, "seed #{PLACEHOLDERS.fetch(:seed)}")
        normalized = normalized.gsub(/\b[0-9]{4}-[0-9]{2}-[0-9]{2}[T\s][0-9:.+-Z]+\b/, PLACEHOLDERS.fetch(:timestamp))
        normalized = normalized.gsub(/\b[0-9]{4}-[0-9]{2}-[0-9]{2}\b/, PLACEHOLDERS.fetch(:timestamp))
        normalized.gsub(/\b[0-9]{2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]+)?\b/, PLACEHOLDERS.fetch(:timestamp))
      end
    end
  end
end
