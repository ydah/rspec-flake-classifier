# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    module Classify
      Label = Struct.new(:category, :confidence, :evidence, :action, keyword_init: true) do
        def to_h
          {
            "category" => category,
            "confidence" => confidence,
            "evidence" => evidence,
            "action" => action
          }
        end
      end

      class Result
        attr_reader :status, :labels, :evidence

        def initialize(status:, labels:, evidence: [])
          @status = status.to_s
          @labels = labels.sort_by { |label| -label.confidence.to_f }
          @evidence = evidence
        end

        def primary_label
          labels.first
        end

        def flaky?
          status == "flaky" || !labels.empty?
        end

        def to_h
          {
            "status" => status,
            "labels" => labels.map(&:to_h),
            "evidence" => evidence
          }
        end
      end
    end
  end
end
