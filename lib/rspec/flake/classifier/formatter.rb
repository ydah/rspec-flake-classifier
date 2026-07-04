# frozen_string_literal: true

require "json"
require "cgi"
require_relative "../classifier"

module RSpec
  module FlakeClassifier
    class Formatter
      ::RSpec::Core::Formatters.register self, :example_failed, :dump_summary if defined?(::RSpec::Core)

      def initialize(output)
        @output = output
        @failures = []
      end

      def example_failed(notification)
        example = notification.example
        exception = notification_exception(notification, example)
        signature = Signature.from_exception(exception)
        classification = classify(example, exception)
        @failures << failure_hash(example, exception, signature, classification)
      end

      def dump_summary(_notification)
        output.puts(JSON.pretty_generate("failures" => failures))
      end

      private

      attr_reader :output, :failures

      def classify(example, exception)
        stored = example.metadata[:flake_classifier]&.fetch(:classification, nil)
        return stored if stored

        Classify::Classifier.new.classify(message: exception.message, backtrace: exception.backtrace).to_h
      end

      def failure_hash(example, exception, signature, classification)
        labels = Array(classification["labels"]).map { |label| label_category(label) }
        {
          "id" => example.id,
          "description" => example.full_description,
          "file_path" => example.metadata[:file_path],
          "line_number" => example.metadata[:line_number],
          "message" => exception.message,
          "signature" => signature.digest,
          "flaky" => flaky?(classification),
          "labels" => labels,
          "ci" => ci_metadata(example, signature.digest, labels, classification),
          "classification" => classification
        }
      end

      def flaky?(classification)
        classification["status"] == "flaky" || !Array(classification["labels"]).empty?
      end

      def notification_exception(notification, example)
        return notification.exception if notification.respond_to?(:exception)

        example.exception
      end

      def label_category(label)
        return label.fetch("category", label.fetch(:category, label.to_s)) if label.respond_to?(:fetch)

        label.to_s
      end

      def ci_metadata(example, signature, labels, classification)
        {
          "buildkite" => {
            "flaky" => flaky?(classification),
            "flake_signature" => signature,
            "flaky_labels" => labels
          },
          "circleci" => {
            "result" => "failure",
            "source" => example.metadata[:file_path].to_s,
            "run_time" => run_time(example),
            "flaky" => flaky?(classification),
            "flaky_labels" => labels.join(",")
          }
        }
      rescue StandardError
        {
          "buildkite" => { "flaky" => flaky?(classification), "flake_signature" => signature, "flaky_labels" => labels },
          "circleci" => { "result" => "failure", "source" => example.metadata[:file_path].to_s, "flaky" => flaky?(classification), "flaky_labels" => labels.join(",") }
        }
      end

      def run_time(example)
        return nil unless example.respond_to?(:execution_result)
        return nil unless example.execution_result.respond_to?(:run_time)

        example.execution_result.run_time.to_f
      end
    end

    class JUnitFormatter
      ::RSpec::Core::Formatters.register self, :example_failed, :example_passed, :dump_summary if defined?(::RSpec::Core)

      def initialize(output)
        @output = output
        @testcases = []
      end

      def example_passed(notification)
        @testcases << testcase(notification.example)
      end

      def example_failed(notification)
        example = notification.example
        exception = notification.respond_to?(:exception) ? notification.exception : example.exception
        signature = Signature.from_exception(exception)
        classification = classify(example, exception)
        @testcases << testcase(
          example,
          failure: exception.message,
          signature: signature.digest,
          classification: classification
        )
      end

      def dump_summary(_notification)
        output.puts(%(<?xml version="1.0" encoding="UTF-8"?>))
        output.puts(%(<testsuite tests="#{testcases.length}">))
        testcases.each { |attributes| output.puts(render_case(attributes)) }
        output.puts("</testsuite>")
      end

      private

      attr_reader :output, :testcases

      def classify(example, exception)
        stored = example.metadata[:flake_classifier]&.fetch(:classification, nil)
        return stored if stored

        Classify::Classifier.new.classify(message: exception.message, backtrace: exception.backtrace).to_h
      end

      def testcase(example, failure: nil, signature: nil, classification: nil)
        labels = Array(classification&.fetch("labels", nil)).map { |label| label_category(label) }
        {
          "classname" => example.metadata[:file_path].to_s,
          "name" => example.full_description,
          "file" => example.metadata[:file_path].to_s,
          "line" => example.metadata[:line_number].to_s,
          "flaky" => (!labels.empty?).to_s,
          "flaky_labels" => labels.join(","),
          "flake_signature" => signature.to_s,
          "properties" => {
            "buildkite.flaky" => (!labels.empty?).to_s,
            "buildkite.flaky_labels" => labels.join(","),
            "buildkite.flake_signature" => signature.to_s,
            "circleci.flaky" => (!labels.empty?).to_s,
            "circleci.flaky_labels" => labels.join(","),
            "circleci.source" => example.metadata[:file_path].to_s
          },
          "failure" => failure
        }
      end

      def render_case(attributes)
        failure = attributes.delete("failure")
        properties = attributes.delete("properties") || {}
        xml_attributes = attributes.map do |key, value|
          %(#{key}="#{CGI.escapeHTML(value.to_s)}")
        end.join(" ")
        return %(  <testcase #{xml_attributes}>#{render_properties(properties)}</testcase>) unless failure

        %(  <testcase #{xml_attributes}>#{render_properties(properties)}<failure>#{CGI.escapeHTML(failure)}</failure></testcase>)
      end

      def label_category(label)
        return label.fetch("category", label.fetch(:category, label.to_s)) if label.respond_to?(:fetch)

        label.to_s
      end

      def render_properties(properties)
        return "" if properties.empty?

        values = properties.map do |key, value|
          %(    <property name="#{CGI.escapeHTML(key.to_s)}" value="#{CGI.escapeHTML(value.to_s)}"/>)
        end.join
        "<properties>#{values}</properties>"
      end
    end
  end
end
