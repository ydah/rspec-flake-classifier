# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    class ExampleHistory
      def initialize
        @ids = []
      end

      def prior_examples
        @ids.dup
      end

      def record(example)
        id = example.respond_to?(:id) ? example.id : nil
        @ids << id if id && !@ids.include?(id)
      end

      def clear
        @ids.clear
      end
    end
  end
end
